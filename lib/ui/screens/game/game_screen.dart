import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_agigame/audio/agi_sound_player.dart';
import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/domain/sierra_game_session.dart';
import 'package:flutter_agigame/engine/agi_game_engine.dart';
import 'package:flutter_agigame/loader/resource_loader.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/models/user_settings.dart';
import 'package:flutter_agigame/ui/providers/settings_provider.dart';
import 'package:flutter_agigame/ui/widgets/agi_picture_canvas.dart';
import 'package:flutter_agigame/ui/widgets/debug_inspector_dialog.dart';
import 'package:flutter_agigame/ui/widgets/dialog_box_widget.dart';
import 'package:flutter_agigame/ui/widgets/game_playfield_widget.dart';
import 'package:flutter_agigame/ui/widgets/input_prompt_dialog.dart';
import 'package:flutter_agigame/ui/widgets/renderer_diagnostics.dart';
import 'package:flutter_agigame/ui/widgets/inventory_dialog.dart';
import 'package:flutter_agigame/ui/widgets/object_inspection_dialog.dart';
import 'package:flutter_agigame/ui/widgets/save_load_dialog.dart';
import 'package:flutter_agigame/ui/widgets/sidebar_slideout_panel.dart';
import 'package:flutter_agigame/sci/engine/sci_game_engine.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/widgets/sci_debug_inspector_dialog.dart';

/// Main Playable Game Screen for Sierra AGI & SCI games.
///
/// Features:
/// - Top Status Bar (Score, Max Score, Sound Status)
/// - Composite 16-Layer Playfield Viewport
/// - Bottom Text Command Prompt with History (Up/Down arrow recall)
/// - Keyboard Arrow / WASD Directional Controller
/// - Retro Modal Dialog Popups with Unicode text support
/// - Live Speed and Diagnostics Toolbar
class GameScreen extends ConsumerStatefulWidget {
  final AgiResourceLoader? resourceLoader;
  final SciVolumeManager? sciVolumeManager;
  final AgiGameEngine? engine;
  final SierraGameSession? session;
  final int startingRoom;
  final AgiUserSettings? initialSettings;
  final bool? disposeSession;

  const GameScreen({
    super.key,
    this.resourceLoader,
    this.sciVolumeManager,
    this.engine,
    this.session,
    this.startingRoom = 0,
    this.initialSettings,
    this.disposeSession,
  });

  @override
  ConsumerState<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends ConsumerState<GameScreen> {
  late final SierraGameSession _session;
  AgiGameEngine? _agiEngine;
  SciGameEngine? _sciEngine;
  final FocusNode _gameFocusNode = FocusNode();
  String _currentInputText = '';

  final List<String> _commandHistory = [];
  int _historyIndex = -1;

  AgiPictureRenderMode _renderMode = AgiPictureRenderMode.shaderComposited;
  bool _showCrtShader = false;
  bool _showPixelGrid = false;
  bool _renderBlackTextBackgrounds = false;
  bool _correctAspectRatio = true;
  bool _strictIntegerScaling = false;
  SidebarPanelTab? _openPanelTab;
  DateTime? _lastDialogDismissTime;
  ProviderSubscription<AgiUserSettings>? _displaySettingsSub;
  final _rendererDiagnostics = ValueNotifier<RendererDiagnostics?>(null);

  @override
  void initState() {
    super.initState();

    final initSettings = widget.initialSettings;
    if (initSettings != null) {
      _showCrtShader = initSettings.display.showCrtShader;
      _showPixelGrid = initSettings.display.showPixelGrid;
      _renderBlackTextBackgrounds = initSettings.display.renderBlackTextBackgrounds;
      _correctAspectRatio = initSettings.display.correctAspectRatio;
      _strictIntegerScaling = initSettings.display.strictIntegerScaling;
      _renderMode = initSettings.display.renderMode;
    }

    if (widget.session != null) {
      _session = widget.session!;
      if (_session is AgiGameEngine) {
        _agiEngine = _session;
      } else if (_session is SciGameEngine) {
        _sciEngine = _session;
      }
    } else if (widget.engine != null) {
      _agiEngine = widget.engine!;
      _session = _agiEngine!;
    } else if (widget.sciVolumeManager != null) {
      _sciEngine = SciGameEngine(volumeManager: widget.sciVolumeManager!);
      _session = _sciEngine!;
      _sciEngine!.initializeGame();
    } else {
      final soundPlayer = AgiSoundPlayer();
      _agiEngine = AgiGameEngine(
        resourceLoader: widget.resourceLoader,
        soundPlayer: soundPlayer,
      );
      _session = _agiEngine!;
    }

    if (_agiEngine != null) {
      final agi = _agiEngine!;
      if (initSettings != null) {
        agi.setSoundMode(initSettings.audio.soundMode);
        agi.setSynthesizerConfig(initSettings.audio.toSynthesizerConfig());
        agi.aiModel = initSettings.ai.model;
        agi.aiSimilarityThreshold = initSettings.ai.similarityThreshold;
        agi.isAiEnabled = initSettings.ai.enabled;
      }

      if (widget.engine == null && widget.session == null) {
        agi.initializeGame(startingRoom: widget.startingRoom);
        agi.start();
      }
    } else {
      final sci = _sciEngine;
      if (sci != null) {
        if (initSettings != null) {
          sci.setSoundMode(initSettings.audio.soundMode);
          sci.setSynthesizerConfig(initSettings.audio.toSynthesizerConfig());
          sci.setSciMusicDevice(initSettings.audio.sciMusicDevice);
          sci.setMt32RomDirectory(initSettings.audio.mt32RomDirectory);
          sci.setMt32Backend(
              SciMt32Backend.fromName(initSettings.audio.mt32Backend));
          sci.setUnditheredPictures(!initSettings.display.sciEnableDithering);
          sci.aiSimilarityThreshold = initSettings.ai.similarityThreshold;
          sci.isAiEnabled = initSettings.ai.enabled;
        }
      }
      _session.start();
    }

    // Live-sync display settings changed elsewhere (e.g. the launcher AV
    // dialog) while this screen is alive; without this, the locals below
    // would only take effect on the next entry to the game screen.
    try {
      _displaySettingsSub = ref.listenManual<AgiUserSettings>(
        settingsProvider,
        (previous, next) {
          if (!mounted) return;
          setState(() {
            _renderMode = next.display.renderMode;
            _showCrtShader = next.display.showCrtShader;
            _showPixelGrid = next.display.showPixelGrid;
            _renderBlackTextBackgrounds = next.display.renderBlackTextBackgrounds;
            _correctAspectRatio = next.display.correctAspectRatio;
            _strictIntegerScaling = next.display.strictIntegerScaling;
          });
          if (previous?.display.sciEnableDithering != next.display.sciEnableDithering) {
            _sciEngine?.setUnditheredPictures(!next.display.sciEnableDithering);
          }
          // Live device toggle (next-sound semantics in the kernel).
          if (previous?.audio.sciMusicDevice != next.audio.sciMusicDevice) {
            _sciEngine?.setSciMusicDevice(next.audio.sciMusicDevice);
          }
          // Live MT-32 ROM directory (next MT-32 sound start).
          if (previous?.audio.mt32RomDirectory != next.audio.mt32RomDirectory) {
            _sciEngine?.setMt32RomDirectory(next.audio.mt32RomDirectory);
          }
          // Live MT-32 backend (kernel disposes the live session).
          if (previous?.audio.mt32Backend != next.audio.mt32Backend) {
            _sciEngine?.setMt32Backend(
                SciMt32Backend.fromName(next.audio.mt32Backend));
          }
        },
      );
    } catch (_) {
      // Safe fallback if mounted without ProviderScope in unit tests
    }

    _session.onSaveGameRequested = () {
      if (!mounted) return;
      SaveLoadDialog.showSave(context, _session);
    };
    _session.onRestoreGameRequested = () {
      if (!mounted) return;
      SaveLoadDialog.showRestore(context, _session);
    };
    _session.onRestartGameRequested = () {
      if (!mounted) return;
      SaveLoadDialog.showRestartConfirmation(context, _session);
    };
  }

  @override
  void dispose() {
    _rendererDiagnostics.dispose();
    _displaySettingsSub?.close();
    _displaySettingsSub = null;
    _session.onSaveGameRequested = null;
    _session.onRestoreGameRequested = null;
    _session.onRestartGameRequested = null;
    final shouldDispose = widget.disposeSession ?? (widget.engine == null && widget.session == null);
    if (shouldDispose) {
      _session.dispose();
      _agiEngine?.soundPlayer.dispose();
    }
    _gameFocusNode.dispose();
    super.dispose();
  }

  void _handleSubmitCommand([String? text]) {
    final cmd = (text ?? _currentInputText).trim();
    if (cmd.isNotEmpty) {
      _commandHistory.remove(cmd);
      _commandHistory.add(cmd);
      _historyIndex = _commandHistory.length;

      final agi = _agiEngine;
      if (agi != null) {
        // Debug warp: intercepted here, before WORDS.TOK / said().
        // Bang-prefix so it can never collide with a real vocabulary word.
        final lower = cmd.toLowerCase();
        if (lower.startsWith('!tp')) {
          final rest = cmd.substring(3).trim();
          final targetRoom = int.tryParse(rest.split(RegExp(r'\s+')).first);
          if (targetRoom != null && targetRoom >= 0 && targetRoom <= 255) {
            agi.changeRoom(targetRoom);
            agi.tick();
            agi.recordCheckpoint(label: 'Teleport to Room $targetRoom');
            setState(() {
              _currentInputText = '';
            });
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('🚀 Teleported to Room $targetRoom',
                    style: const TextStyle(fontFamily: 'Courier', fontSize: 12)),
                backgroundColor: const Color(0xFF0284C7),
                duration: const Duration(seconds: 2),
              ),
            );
            return;
          }
        }
      }

      _session.submitCommand(cmd);
      setState(() {
        _currentInputText = '';
      });
    }
  }

  void _navigateHistory(int delta) {
    if (_commandHistory.isEmpty) return;

    final newIndex = (_historyIndex + delta).clamp(0, _commandHistory.length);
    if (newIndex != _historyIndex) {
      _historyIndex = newIndex;
      setState(() {
        if (_historyIndex >= 0 && _historyIndex < _commandHistory.length) {
          _currentInputText = _commandHistory[_historyIndex];
        } else {
          _currentInputText = '';
        }
      });
    }
  }

  int _getKeyCode(KeyEvent event) {
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      return 13;
    }
    if (event.logicalKey == LogicalKeyboardKey.space) {
      return 32;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      return 27;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      return 8;
    }
    if (event.logicalKey == LogicalKeyboardKey.tab) {
      return 9;
    }
    if (event.character != null && event.character!.isNotEmpty) {
      return event.character!.codeUnitAt(0);
    }
    if (event.logicalKey.keyLabel.length == 1) {
      return event.logicalKey.keyLabel.toLowerCase().codeUnitAt(0);
    }
    return 0;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.handled;

    final agi = _agiEngine;
    if (agi != null) {
      // 0. If interactive input prompt is open (e.g. get.string / get.num), handle typing and submission regardless of focus
      if (agi.activeInputPrompt != null) {
        final prompt = agi.activeInputPrompt!;
        if (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) {
          agi.submitInputPrompt(prompt.currentText);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          agi.cancelInputPrompt();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.backspace) {
          if (prompt.currentText.isNotEmpty) {
            final newText = prompt.currentText.substring(0, prompt.currentText.length - 1);
            agi.updateInputPrompt(newText);
          }
          return KeyEventResult.handled;
        }
        if (event.character != null &&
            event.character!.isNotEmpty &&
            !HardwareKeyboard.instance.isControlPressed &&
            !HardwareKeyboard.instance.isMetaPressed &&
            !HardwareKeyboard.instance.isAltPressed) {
          final char = event.character!;
          final code = char.codeUnitAt(0);
          if (code >= 32 && code <= 126) {
            if (prompt.type == AgiInputPromptType.number && (code < 48 || code > 57)) {
              return KeyEventResult.handled; // ignore non-digit for numeric prompts
            }
            if (prompt.maxLen > 0 && prompt.currentText.length >= prompt.maxLen) {
              return KeyEventResult.handled; // ignore when at max length
            }
            agi.updateInputPrompt(prompt.currentText + char);
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.handled;
      }

      // 1. If modal text dialog is open, Enter/Space/Escape dismisses it
      if (agi.activeDialog != null && agi.activeDialog!.isModal) {
        if (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter ||
            event.logicalKey == LogicalKeyboardKey.space ||
            event.logicalKey == LogicalKeyboardKey.escape) {
          final now = DateTime.now();
          if (_lastDialogDismissTime == null || now.difference(_lastDialogDismissTime!).inMilliseconds > 150) {
            _lastDialogDismissTime = now;
            agi.dismissDialog();
          }
        }
        return KeyEventResult.handled;
      }

      // 2. If object inspection modal is open, Enter/Space/Escape dismisses it
      if (agi.inspectingObjectNumber != null) {
        if (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter ||
            event.logicalKey == LogicalKeyboardKey.space ||
            event.logicalKey == LogicalKeyboardKey.escape) {
          agi.closeObjectInspection();
        }
        return KeyEventResult.handled;
      }

      // 3. If inventory dialog is open, Tab or Escape dismisses it; other keys handled by dialog
      if (agi.isInventoryOpen) {
        if (event.logicalKey == LogicalKeyboardKey.tab ||
            event.logicalKey == LogicalKeyboardKey.escape) {
          agi.closeInventory();
        }
        return KeyEventResult.handled;
      }

      // 4. If full text screen is active (e.g. Help or About screen), any key sends keypress and ticks engine
      if (agi.isTextScreen) {
        agi.handleKeyPress(_getKeyCode(event));
        agi.tick();
        return KeyEventResult.handled;
      }

      // 4. If Menu system is open, route navigation and item selection
      if (agi.isMenuOpen) {
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          agi.closeMenu();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          agi.navigateMenuLeft();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
          agi.navigateMenuRight();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          agi.navigateMenuUp();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          agi.navigateMenuDown();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.home) {
          agi.menuManager.navigateHome();
          setState(() {});
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.end) {
          agi.menuManager.navigateEnd();
          setState(() {});
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.pageUp) {
          agi.menuManager.navigatePageUp();
          setState(() {});
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.pageDown) {
          agi.menuManager.navigatePageDown();
          setState(() {});
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter ||
            event.logicalKey == LogicalKeyboardKey.space) {
          agi.selectMenuItem();
          return KeyEventResult.handled;
        }
        return KeyEventResult.handled;
      }

      // 5. ESC opens Menu Bar (if menu is available and enabled)
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        if (_currentInputText.isNotEmpty) {
          setState(() {
            _currentInputText = '';
          });
          return KeyEventResult.handled;
        } else if (agi.menuManager.isAvailable && agi.memory.getFlag(14)) {
          agi.openMenu();
          return KeyEventResult.handled;
        }
      }

      // 6. Tab opens Inventory screen
      if (event.logicalKey == LogicalKeyboardKey.tab) {
        agi.openInventory();
        return KeyEventResult.handled;
      }

      // Trigger registered controller shortcuts via set.key mappings
      final controllerTriggered = agi.controllerManager.handleKeyEvent(event, agi.memory);
      if (controllerTriggered) {
        return KeyEventResult.handled;
      }
    }

    // F12 or Ctrl+D / Cmd+D opens Debug Inspector (AGI or SCI)
    if (event.logicalKey == LogicalKeyboardKey.f12 ||
        ((HardwareKeyboard.instance.isControlPressed ||
                HardwareKeyboard.instance.isMetaPressed) &&
            event.logicalKey == LogicalKeyboardKey.keyD)) {
      if (agi != null) {
        DebugInspectorDialog.show(context, agi, rendererDiagnostics: _rendererDiagnostics.value);
        return KeyEventResult.handled;
      } else if (_sciEngine != null) {
        SciDebugInspectorDialog.show(context, _sciEngine!, rendererDiagnostics: _rendererDiagnostics.value);
        return KeyEventResult.handled;
      }
    }

    final isSciWindowOpen =
        _sciEngine != null && _sciEngine!.kernel.windowManager.windowStack.isNotEmpty;

    // 5. Direction controls ALWAYS control Ego/Session (unless an SCI modal
    // window is active or an SCI pull-down menu is open, when arrows navigate
    // the menu instead of walking Ego).
    final isSciMenuOpen =
        _sciEngine != null && _sciEngine!.kernel.menuBar.openMenuId != null;
    if (!isSciWindowOpen && !isSciMenuOpen) {
      switch (event.logicalKey) {
        case LogicalKeyboardKey.arrowUp:
        case LogicalKeyboardKey.numpad8:
          _session.handleDirection(1);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.numpad9:
          _session.handleDirection(2);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowRight:
        case LogicalKeyboardKey.numpad6:
          _session.handleDirection(3);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.numpad3:
          _session.handleDirection(4);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowDown:
        case LogicalKeyboardKey.numpad2:
          _session.handleDirection(5);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.numpad1:
          _session.handleDirection(6);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowLeft:
        case LogicalKeyboardKey.numpad4:
          _session.handleDirection(7);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.numpad7:
          _session.handleDirection(8);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.numpad5:
          _session.handleDirection(0); // Stop
          return KeyEventResult.handled;
      }
    }

    if (event.logicalKey == LogicalKeyboardKey.shiftLeft ||
        event.logicalKey == LogicalKeyboardKey.shiftRight ||
        event.logicalKey == LogicalKeyboardKey.controlLeft ||
        event.logicalKey == LogicalKeyboardKey.controlRight ||
        event.logicalKey == LogicalKeyboardKey.altLeft ||
        event.logicalKey == LogicalKeyboardKey.altRight ||
        event.logicalKey == LogicalKeyboardKey.metaLeft ||
        event.logicalKey == LogicalKeyboardKey.metaRight) {
      return KeyEventResult.handled;
    }

    final rawKey = _getKeyCode(event);
    final isShift = HardwareKeyboard.instance.isShiftPressed;
    final isCtrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;
    final ascii = (event.character != null && event.character!.isNotEmpty)
        ? event.character!.codeUnitAt(0)
        : rawKey;

    // --- SCI0 Modal Keyboard & Window Handling ---
    if (_sciEngine != null) {
      if (event.logicalKey == LogicalKeyboardKey.tab) {
        if (!isSciWindowOpen &&
            _session.isInputEnabled &&
            _currentInputText.isEmpty) {
          // No SCI script maps TAB; route it through the game's own inventory
          // Said handler, exactly as if "inventory" had been typed.
          _sciEngine!.submitCommand('inventory');
        }
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.enter ||
          event.logicalKey == LogicalKeyboardKey.numpadEnter) {
        // User.doit treats both Enter and Space as "open the parser".
        // Always post 13 so Print "press enter" waits see the real key.
        _session.handleKeyPress(13, ascii: 13);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.space) {
        _session.handleKeyPress(32, ascii: 32);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        _session.handleKeyPress(27, ascii: 27);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.backspace) {
        _session.handleKeyPress(8, ascii: 8);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.delete) {
        _session.handleKeyPress(0x7F, ascii: 0x7F);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.home) {
        _session.handleKeyPress(0x4700, ascii: 0);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.end) {
        _session.handleKeyPress(0x4F00, ascii: 0);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
          event.logicalKey == LogicalKeyboardKey.numpad4) {
        _session.handleKeyPress(0x4B00, ascii: 0);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
          event.logicalKey == LogicalKeyboardKey.numpad6) {
        _session.handleKeyPress(0x4D00, ascii: 0);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowUp ||
          event.logicalKey == LogicalKeyboardKey.numpad8) {
        _session.handleKeyPress(0x4800, ascii: 0);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
          event.logicalKey == LogicalKeyboardKey.numpad2) {
        _session.handleKeyPress(0x5000, ascii: 0);
        return KeyEventResult.handled;
      }
      final fKeyMap = <LogicalKeyboardKey, int>{
        LogicalKeyboardKey.f1: 0x3B00,
        LogicalKeyboardKey.f2: 0x3C00,
        LogicalKeyboardKey.f3: 0x3D00,
        LogicalKeyboardKey.f4: 0x3E00,
        LogicalKeyboardKey.f5: 0x3F00,
        LogicalKeyboardKey.f6: 0x4000,
        LogicalKeyboardKey.f7: 0x4100,
        LogicalKeyboardKey.f8: 0x4200,
        LogicalKeyboardKey.f9: 0x4300,
        LogicalKeyboardKey.f10: 0x4400,
      };
      final fCode = fKeyMap[event.logicalKey];
      if (fCode != null) {
        _session.handleKeyPress(fCode, ascii: 0, shift: isShift, ctrl: isCtrl, alt: isAlt);
        return KeyEventResult.handled;
      }

      _session.handleKeyPress(rawKey, ascii: ascii, shift: isShift, ctrl: isCtrl, alt: isAlt);
      return KeyEventResult.handled;
    }

    // --- AGI-style Keyboard & Integrated Prompt Handling ---
    _session.handleKeyPress(rawKey, ascii: ascii, shift: isShift, ctrl: isCtrl, alt: isAlt);

    // 6. Command history navigation via PageUp/PageDown or F3
    if (event.logicalKey == LogicalKeyboardKey.pageUp ||
        event.logicalKey == LogicalKeyboardKey.f3) {
      _navigateHistory(-1);
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.pageDown) {
      _navigateHistory(1);
      return KeyEventResult.handled;
    }

    // 7. Command prompt input (when input is enabled)
    if (_session.isInputEnabled) {
      if (event.logicalKey == LogicalKeyboardKey.enter ||
          event.logicalKey == LogicalKeyboardKey.numpadEnter) {
        _handleSubmitCommand();
        return KeyEventResult.handled;
      } else if (event.logicalKey == LogicalKeyboardKey.backspace) {
        if (_currentInputText.isNotEmpty) {
          setState(() {
            _currentInputText = _currentInputText.substring(0, _currentInputText.length - 1);
          });
        }
        return KeyEventResult.handled;
      } else if (event.logicalKey == LogicalKeyboardKey.escape) {
        if (_currentInputText.isNotEmpty) {
          setState(() {
            _currentInputText = '';
          });
        }
        return KeyEventResult.handled;
      } else if ((event.logicalKey == LogicalKeyboardKey.space || event.character == ' ') &&
          _currentInputText.isEmpty &&
          _commandHistory.isNotEmpty) {
        // Spacebar on empty input recalls the last entered command
        setState(() {
          _currentInputText = _commandHistory.last;
          _historyIndex = _commandHistory.length - 1;
        });
        return KeyEventResult.handled;
      } else if (event.character != null &&
          event.character!.isNotEmpty &&
          !HardwareKeyboard.instance.isControlPressed &&
          !HardwareKeyboard.instance.isMetaPressed &&
          !HardwareKeyboard.instance.isAltPressed) {
        final char = event.character!;
        final code = char.codeUnitAt(0);
        if (code >= 32 && code <= 126) {
          setState(() {
            _currentInputText = _currentInputText + char;
          });
          return KeyEventResult.handled;
        }
      }
    }

    return KeyEventResult.handled;
  }

  void _safeUpdateDisplay({
    bool? showCrtShader,
    bool? showPixelGrid,
    bool? renderBlackTextBackgrounds,
    bool? correctAspectRatio,
    bool? strictIntegerScaling,
    AgiPictureRenderMode? renderMode,
  }) {
    try {
      ref.read(settingsProvider.notifier).updateDisplay(
            showCrtShader: showCrtShader,
            showPixelGrid: showPixelGrid,
            renderBlackTextBackgrounds: renderBlackTextBackgrounds,
            correctAspectRatio: correctAspectRatio,
            strictIntegerScaling: strictIntegerScaling,
            renderMode: renderMode,
          );
    } catch (_) {
      // Safe fallback if mounted without ProviderScope in unit tests
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_agiEngine != null) {
      try {
        final settings = ref.watch(settingsProvider);
        _agiEngine!.aiModel = settings.ai.model;
        _agiEngine!.aiSimilarityThreshold = settings.ai.similarityThreshold;
        _agiEngine!.isAiEnabled = settings.ai.enabled;
      } catch (_) {}
    } else if (_sciEngine != null) {
      try {
        final settings = ref.watch(settingsProvider);
        _sciEngine!.aiSimilarityThreshold = settings.ai.similarityThreshold;
        _sciEngine!.isAiEnabled = settings.ai.enabled;
      } catch (_) {}
    }

    return Focus(
      focusNode: _gameFocusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Row(
            children: [
              _buildLeftSidebar(),
              _openPanelTab != null
                  ? ListenableBuilder(
                      listenable: _session,
                      builder: (context, _) => _buildSlideoutPanel(),
                    )
                  : _buildSlideoutPanel(),
              Expanded(
                child: Container(
                  color: Colors.black,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      // Playfield paints from the session listenable; it is not
                      // rebuilt on every tick (see GamePlayfieldWidget).
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: GamePlayfieldWidget(
                            session: _session,
                            engine: _agiEngine,
                            renderMode: _renderMode,
                            showCrtShader: _showCrtShader,
                            showPixelGrid: _showPixelGrid,
                            renderBlackTextBackgrounds: _renderBlackTextBackgrounds,
                            correctAspectRatio: _correctAspectRatio,
                            strictIntegerScaling: _strictIntegerScaling,
                            currentInputText: _currentInputText,
                            onCanvasTap: (_) => _gameFocusNode.requestFocus(),
                            diagnostics: _rendererDiagnostics,
                          ),
                        ),
                      ),
                      if (_agiEngine != null)
                        ListenableBuilder(
                          listenable: _agiEngine!,
                          builder: (context, _) {
                            final agi = _agiEngine!;
                            return Stack(
                              fit: StackFit.expand,
                              children: [
                                if (agi.activeDialog != null)
                                  Positioned.fill(
                                    child: DialogBoxWidget(
                                      dialogState: agi.activeDialog!,
                                      onDismiss: agi.dismissDialog,
                                      correctAspectRatio: _correctAspectRatio,
                                      strictIntegerScaling: _strictIntegerScaling,
                                    ),
                                  ),
                                if (agi.activeInputPrompt != null)
                                  Positioned.fill(
                                    child: InputPromptDialog(
                                      promptState: agi.activeInputPrompt!,
                                      onChanged: agi.updateInputPrompt,
                                      onSubmit: agi.submitInputPrompt,
                                      onCancel: agi.cancelInputPrompt,
                                    ),
                                  ),
                                if (agi.isInventoryOpen &&
                                    agi.inspectingObjectNumber == null)
                                  Positioned.fill(
                                    child: InventoryDialog(
                                      engine: agi,
                                      onDone: (selected) =>
                                          agi.closeInventory(selected),
                                      correctAspectRatio: _correctAspectRatio,
                                      strictIntegerScaling: _strictIntegerScaling,
                                    ),
                                  ),
                                if (agi.inspectingObjectNumber != null)
                                  Positioned.fill(
                                    child: ObjectInspectionDialog(
                                      engine: agi,
                                      objectNumber: agi.inspectingObjectNumber!,
                                      onClose: agi.closeObjectInspection,
                                      correctAspectRatio: _correctAspectRatio,
                                      strictIntegerScaling: _strictIntegerScaling,
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSlideoutPanel() {
    return SidebarSlideoutPanel(
      isOpen: _openPanelTab != null,
      activeTab: _openPanelTab ?? (_session.soundPlayer != null ? SidebarPanelTab.audio : SidebarPanelTab.video),
      session: _session,
      engine: _agiEngine,
      onTabChanged: (tab) => setState(() => _openPanelTab = tab),
      onClose: () => setState(() => _openPanelTab = null),
      showCrtShader: _showCrtShader,
      onCrtShaderChanged: (val) {
        setState(() => _showCrtShader = val);
        _safeUpdateDisplay(showCrtShader: val);
      },
      showPixelGrid: _showPixelGrid,
      onPixelGridChanged: (val) {
        setState(() => _showPixelGrid = val);
        _safeUpdateDisplay(showPixelGrid: val);
      },
      renderBlackTextBackgrounds: _renderBlackTextBackgrounds,
      onRenderBlackTextBackgroundsChanged: (val) {
        setState(() => _renderBlackTextBackgrounds = val);
        _safeUpdateDisplay(renderBlackTextBackgrounds: val);
      },
      correctAspectRatio: _correctAspectRatio,
      onAspectRatioChanged: (val) {
        setState(() => _correctAspectRatio = val);
        _safeUpdateDisplay(correctAspectRatio: val);
      },
      strictIntegerScaling: _strictIntegerScaling,
      onStrictIntegerScalingChanged: (val) {
        setState(() => _strictIntegerScaling = val);
        _safeUpdateDisplay(strictIntegerScaling: val);
      },
      renderMode: _renderMode,
      onRenderModeChanged: (mode) {
        setState(() => _renderMode = mode);
        _safeUpdateDisplay(renderMode: mode);
      },
    );
  }

  Widget _buildLeftSidebar() {
    return Container(
      width: 42,
      decoration: const BoxDecoration(
        color: AgiTheme.egaDarkSurface,
        border: Border(right: BorderSide(color: AgiTheme.egaBorder)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 4),

          // Exit Game
          IconButton(
            icon: const Icon(Icons.arrow_back, size: 18, color: AgiTheme.egaCyan),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            onPressed: () => Navigator.of(context).pop(),
            tooltip: 'Exit Game',
          ),

          const Divider(height: 10, thickness: 1, color: AgiTheme.egaBorder),

          // Pause / Play toggle & Single Step (scoped to session state)
          ListenableBuilder(
            listenable: _session,
            builder: (context, _) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: Icon(
                      _session.isPaused ? Icons.play_arrow : Icons.pause,
                      size: 18,
                      color: _session.isPaused ? AgiTheme.egaGreen : AgiTheme.egaAmber,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    onPressed: () {
                      if (_session.isPaused) {
                        _session.resume();
                      } else {
                        _session.pause();
                      }
                    },
                    tooltip: _session.isPaused ? 'Resume Engine' : 'Pause Engine',
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next, size: 18, color: AgiTheme.egaCyan),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    onPressed: _session.isPaused ? () => _session.tick() : null,
                    tooltip: 'Step Single Cycle',
                  ),
                ],
              );
            },
          ),

          // Save Game (F5)
          IconButton(
            icon: const Icon(
              Icons.save_outlined,
              size: 18,
              color: Color(0xFF22C55E),
            ),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            onPressed: () => SaveLoadDialog.showSave(context, _session),
            tooltip: 'Save Game (F5)',
          ),

          // Restore Game (F7)
          IconButton(
            icon: const Icon(
              Icons.folder_open_outlined,
              size: 18,
              color: AgiTheme.egaCyan,
            ),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            onPressed: () => SaveLoadDialog.showRestore(context, _session),
            tooltip: 'Restore Game (F7)',
          ),

          // Restart Game (F9)
          IconButton(
            icon: const Icon(
              Icons.replay,
              size: 18,
              color: AgiTheme.egaRed,
            ),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            onPressed: () => SaveLoadDialog.showRestartConfirmation(context, _session),
            tooltip: 'Restart Game (F9)',
          ),

          const Divider(height: 10, thickness: 1, color: AgiTheme.egaBorder),

          // Speed Selection (Available for both AGI and SCI sessions)
          ListenableBuilder(
            listenable: _session,
            builder: (context, _) {
              return PopupMenuButton<double>(
                initialValue: _session.speedHz,
                tooltip: 'Cycle Speed (${_session.speedHz.toStringAsFixed(1)} Hz)',
                icon: const Icon(Icons.speed, size: 18, color: AgiTheme.egaAmber),
                padding: EdgeInsets.zero,
                onSelected: (hz) => _session.setSpeedHz(hz),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 10.0, child: Text('Slow (10 Hz / delay 3)')),
                  PopupMenuItem(value: 20.0, child: Text('Normal (20 Hz / delay 2)')),
                  PopupMenuItem(value: 30.0, child: Text('Fast (30 Hz / delay 1)')),
                  PopupMenuItem(value: 60.0, child: Text('Fastest (60 Hz / delay 0)')),
                ],
              );
            },
          ),

          // Sound Options Slideout Button
          if (_session.soundPlayer != null) ...[
            ListenableBuilder(
              listenable: _session,
              builder: (context, _) {
                final isAudioOpen = _openPanelTab == SidebarPanelTab.audio;
                IconData soundIcon;
                Color soundColor;
                String soundLabel;

                if (!_session.isSoundOn || _session.soundMode == AgiSoundMode.off) {
                  soundIcon = Icons.volume_off;
                  soundColor = AgiTheme.egaMuted;
                  soundLabel = 'Sound: OFF';
                } else {
                  switch (_session.soundMode) {
                    case AgiSoundMode.off:
                      soundIcon = Icons.volume_off;
                      soundColor = AgiTheme.egaMuted;
                      soundLabel = 'Sound: OFF';
                      break;
                    case AgiSoundMode.ibmPc:
                      soundIcon = Icons.speaker;
                      soundColor = AgiTheme.egaAmber;
                      soundLabel = 'Sound: IBM PC Speaker';
                      break;
                    case AgiSoundMode.pcJr:
                      soundIcon = Icons.volume_down;
                      soundColor = AgiTheme.egaCyan;
                      soundLabel = 'Sound: PCjr / Tandy 3-Voice';
                      break;
                    case AgiSoundMode.enhanced:
                      soundIcon = Icons.auto_awesome;
                      soundColor = AgiTheme.egaMagenta;
                      soundLabel = 'Sound: Enhanced Mode';
                      break;
                    case AgiSoundMode.fm:
                      soundIcon = Icons.graphic_eq;
                      soundColor = AgiTheme.egaMagenta;
                      soundLabel = 'Sound: FM Presets';
                      break;
                  }
                }

                return Container(
                  decoration: BoxDecoration(
                    color: isAudioOpen ? const Color(0xFF1E3A5F) : Colors.transparent,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: IconButton(
                    icon: Icon(soundIcon, size: 18, color: soundColor),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    onPressed: () {
                      setState(() {
                        _openPanelTab = isAudioOpen ? null : SidebarPanelTab.audio;
                      });
                    },
                    tooltip: '$soundLabel (Click for Audio Panel / F2 toggle)',
                  ),
                );
              },
            ),
          ] else ...[
            IconButton(
              icon: const Icon(Icons.volume_off, size: 18, color: AgiTheme.egaMuted),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              onPressed: null,
              tooltip: 'Sound: OFF',
            ),
          ],

          // Display / Video Options Slideout Button
          Builder(
            builder: (context) {
              final isVideoOpen = _openPanelTab == SidebarPanelTab.video;
              return Container(
                decoration: BoxDecoration(
                  color: isVideoOpen ? const Color(0xFF1E3A5F) : Colors.transparent,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: IconButton(
                  icon: Icon(
                    Icons.tv,
                    size: 18,
                    color: isVideoOpen
                        ? AgiTheme.egaWhite
                        : (_showCrtShader || _showPixelGrid ? AgiTheme.egaCyan : AgiTheme.egaMuted),
                  ),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  onPressed: () {
                    setState(() {
                      _openPanelTab = isVideoOpen ? null : SidebarPanelTab.video;
                    });
                  },
                  tooltip: 'Display & Video Options',
                ),
              );
            },
          ),

          if (_agiEngine != null) ...[
            // AI Command Parser Slideout Button
            ListenableBuilder(
              listenable: _agiEngine!,
              builder: (context, _) {
                final isAiOpen = _openPanelTab == SidebarPanelTab.ai;
                final isAiEnabled = _agiEngine!.isAiEnabled;
                final isAiIndexing = _agiEngine!.isAiIndexing;
                return Container(
                  decoration: BoxDecoration(
                    color: isAiOpen ? const Color(0xFF1E3A5F) : Colors.transparent,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: Icon(
                          Icons.auto_awesome,
                          size: 18,
                          color: isAiOpen
                              ? AgiTheme.egaWhite
                              : (isAiEnabled ? AgiTheme.egaCyan : AgiTheme.egaMuted),
                        ),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        onPressed: () {
                          setState(() {
                            _openPanelTab = isAiOpen ? null : SidebarPanelTab.ai;
                          });
                        },
                        tooltip: isAiIndexing
                            ? 'AI: Optimizing vocabulary cache...'
                            : (isAiEnabled
                                ? 'AI Commands: ON (Click for AI Options)'
                                : 'AI Commands: OFF (Click for AI Options)'),
                      ),
                      if (isAiIndexing) ...[
                        const SizedBox(width: 2),
                        const SizedBox(
                          width: 10,
                          height: 10,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AgiTheme.egaCyan,
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Text(
                          'Indexing AI...',
                          style: TextStyle(
                            fontFamily: 'SierraAGI',
                            fontSize: 10,
                            color: AgiTheme.egaCyan,
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                    ],
                  ),
                );
              },
            ),

            const Spacer(),

            // Restore last manual checkpoint, or last room-entry if none exist.
            ListenableBuilder(
              listenable: _agiEngine!,
              builder: (context, _) {
                final snap = _agiEngine!.lastRetryCheckpoint;
                return IconButton(
                  icon: Icon(
                    Icons.restore,
                    size: 18,
                    color: snap == null ? AgiTheme.egaMuted : AgiTheme.egaAmber,
                  ),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  onPressed: snap == null
                      ? null
                      : () {
                          final label = snap.label;
                          _agiEngine!.restoreLastRetryCheckpoint();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Restored: $label',
                                style: const TextStyle(fontFamily: 'Courier', fontSize: 12),
                              ),
                              duration: const Duration(seconds: 2),
                              backgroundColor: AgiTheme.egaCardSurface,
                            ),
                          );
                        },
                  tooltip: snap == null
                      ? 'Restore last checkpoint (none yet)'
                      : 'Restore: ${snap.label}',
                );
              },
            ),

            // Quick-Capture Checkpoint Snapshot (Instant save-state)
            IconButton(
              icon: const Icon(Icons.camera_alt_outlined, size: 18, color: AgiTheme.egaCyan),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              onPressed: () {
                final snap = _agiEngine!.recordCheckpoint();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('📸 Captured: ${snap.label}',
                        style: const TextStyle(fontFamily: 'Courier', fontSize: 12)),
                    duration: const Duration(seconds: 2),
                    backgroundColor: AgiTheme.egaCardSurface,
                  ),
                );
              },
              tooltip: 'Quick-Capture Checkpoint Snapshot',
            ),

            // Debug Inspector & Checkpoint button (F12)
            IconButton(
              icon: const Icon(Icons.bug_report, size: 18, color: AgiTheme.egaGreen),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              onPressed: () => DebugInspectorDialog.show(context, _agiEngine!, rendererDiagnostics: _rendererDiagnostics.value),
              tooltip: 'Debug Inspector & Checkpoints (F12)',
            ),
          ] else if (_sciEngine != null) ...[
            const Spacer(),

            // Restore last checkpoint (disabled for SCI)
            IconButton(
              icon: const Icon(Icons.restore, size: 18, color: AgiTheme.egaMuted),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              onPressed: null,
              tooltip: 'Checkpoints - Planned for Stage 15',
            ),

            // Copy State JSON Snapshot (Instant diagnostic capture)
            IconButton(
              icon: const Icon(Icons.camera_alt_outlined, size: 18, color: AgiTheme.egaCyan),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              onPressed: () {
                final json = _sciEngine!.exportStateJson(pretty: true);
                Clipboard.setData(ClipboardData(text: json));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('📸 SCI Engine State JSON copied to clipboard!',
                        style: TextStyle(fontFamily: 'Courier', fontSize: 12)),
                    duration: Duration(seconds: 2),
                    backgroundColor: AgiTheme.egaCardSurface,
                  ),
                );
              },
              tooltip: 'Copy State JSON Snapshot',
            ),

            // SCI Debug Inspector button (F12)
            IconButton(
              icon: const Icon(Icons.bug_report, size: 18, color: AgiTheme.egaGreen),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              onPressed: () => SciDebugInspectorDialog.show(context, _sciEngine!, rendererDiagnostics: _rendererDiagnostics.value),
              tooltip: 'SCI Debug Inspector (F12)',
            ),
          ] else
            const Spacer(),

          const SizedBox(height: 6),
        ],
      ),
    );
  }
}
