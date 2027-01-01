import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/widgets/music/music_shortcuts_dialog.dart';

/// Binds keyboard playback shortcuts for Music pages and the audio player
/// (#6087): Space plays or pauses, ← / → seek 10 s (15 s / 30 s for long
/// audio), Shift+← / Shift+→ move to the previous or next song, ↑ / ↓ turn
/// the volume up or down 10%, M mutes, S toggles shuffle, R cycles repeat,
/// and ? opens [MusicShortcutsDialog].
///
/// Uses a [FocusScope] with `traversalEdgeBehavior: parentScope` so Tab still
/// moves on to the mini player bar while leaving a text field (such as
/// Music search) returns focus here. Never fires while typing in an
/// [EditableText], while a dialog, sheet, popup menu, `MenuAnchor`, or drawer
/// is open, or when a focused button can activate on Space (preventing a
/// double-toggle). ↑ / ↓ are left alone while a control has keyboard focus,
/// so they still move focus through a list, and a focused slider takes them
/// itself. When no song is loaded, playback keys are a silent no-op.
class MusicKeyboardShortcuts extends StatefulWidget {
  /// Wraps [child] with music keyboard shortcuts targeting [player] (or
  /// [MusicPlayerController.instance] when null).
  const MusicKeyboardShortcuts({required this.child, this.player, super.key});

  /// The Music page or audio player covered by these shortcuts.
  final Widget child;

  /// The player controlled by the shortcuts; defaults to the app's own.
  final MusicPlayerController? player;

  @override
  State<MusicKeyboardShortcuts> createState() => _MusicKeyboardShortcutsState();
}

class _MusicKeyboardShortcutsState extends State<MusicKeyboardShortcuts> {
  final FocusScopeNode _scopeNode = FocusScopeNode(
    debugLabel: 'MusicKeyboardShortcuts',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );

  MusicPlayerController get _player =>
      widget.player ?? MusicPlayerController.instance;

  @override
  void dispose() {
    _scopeNode.dispose();
    super.dispose();
  }

  static bool _isBlockedByInputOrOverlay(BuildContext? focusContext) {
    if (focusContext == null) return false;
    if (focusContext.widget is EditableText ||
        focusContext.findAncestorWidgetOfExactType<EditableText>() != null) {
      return true;
    }
    if (MenuController.maybeOf(focusContext)?.isOpen == true) {
      return true;
    }
    if (focusContext.findAncestorWidgetOfExactType<Drawer>() != null) {
      return true;
    }
    final scaffold = Scaffold.maybeOf(focusContext);
    if (scaffold != null &&
        (scaffold.isDrawerOpen || scaffold.isEndDrawerOpen)) {
      return true;
    }
    return false;
  }

  static bool _hasFocusedControl(BuildContext? focusContext) {
    if (focusContext == null) return false;
    final activate = Actions.maybeFind<ActivateIntent>(focusContext);
    if (activate != null && activate.isEnabled(const ActivateIntent())) {
      return true;
    }
    final buttonActivate = Actions.maybeFind<ButtonActivateIntent>(
      focusContext,
    );
    if (buttonActivate != null &&
        buttonActivate.isEnabled(const ButtonActivateIntent())) {
      return true;
    }
    return false;
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (ModalRoute.of(context)?.isCurrent == false) {
      return KeyEventResult.ignored;
    }
    final primaryFocus = FocusManager.instance.primaryFocus;
    final focusContext = primaryFocus?.context;
    if (_isBlockedByInputOrOverlay(focusContext)) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    // "?" arrives as the question key, or as slash with the character "?"
    // (US Shift+/) and other shifted keys on international layouts.
    if (event.logicalKey == LogicalKeyboardKey.question ||
        event.character == '?') {
      if (event is KeyDownEvent) {
        unawaited(MusicShortcutsDialog.show(context));
      }
      return KeyEventResult.handled;
    }
    final player = _player;
    if (player.track == null) return KeyEventResult.ignored;
    final shift = keyboard.isShiftPressed;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.space:
        if (shift) return KeyEventResult.ignored;
        if (primaryFocus != _scopeNode && _hasFocusedControl(focusContext)) {
          return KeyEventResult.ignored;
        }
        // A held Space would otherwise flicker between play and pause.
        if (event is KeyDownEvent) player.togglePlay();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowLeft:
        if (shift) {
          if (event is KeyDownEvent) player.previous();
        } else {
          player.seekBack();
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
        if (shift) {
          if (event is KeyDownEvent) player.next();
        } else {
          player.seekForward();
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown:
        if (shift) return KeyEventResult.ignored;
        if (primaryFocus != _scopeNode && _hasFocusedControl(focusContext)) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          player.volumeUp();
        } else {
          player.volumeDown();
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyM:
        if (shift) return KeyEventResult.ignored;
        if (event is KeyDownEvent) player.toggleMute();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyS:
        if (shift) return KeyEventResult.ignored;
        if (event is KeyDownEvent) player.queue.toggleShuffle();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyR:
        if (shift) return KeyEventResult.ignored;
        if (event is KeyDownEvent) player.queue.cycleRepeat();
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) => FocusScope(
    node: _scopeNode,
    autofocus: true,
    onKeyEvent: _handleKey,
    child: widget.child,
  );
}
