import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'github_distribution.dart';
import 'game_audio.dart';
import 'voice_calls.dart';

class LoveGameView extends StatefulWidget {
  LoveGameView.official({
    super.key,
    required GameRelease game,
    this.mode = 'solo',
    this.fresh = false,
    this.match,
    this.matchPages,
    this.onFinalAction,
    this.onMove,
    this.onTurn,
    this.opponentName,
    this.paused = false,
  }) : reference = {
         ...game.playerReference,
         'localSaves': game.supportsLocalSaves,
       };

  LoveGameView.imported({super.key, required String id, this.paused = false})
    : reference = {'id': id},
      mode = 'solo',
      fresh = false,
      match = null,
      matchPages = null,
      onFinalAction = null,
      onMove = null,
      onTurn = null,
      opponentName = null;

  final Map<String, Object> reference;
  final String mode;
  final bool fresh;
  final String? match, opponentName;
  final List<String>? matchPages;
  final ValueChanged<String>? onFinalAction;
  final ValueChanged<int>? onMove;
  final ValueChanged<String>? onTurn;
  final bool paused;

  @override
  State<LoveGameView> createState() => LoveGameViewState();
}

class LoveGameViewState extends State<LoveGameView>
    with WidgetsBindingObserver {
  MethodChannel? _channel;
  String _audio = '100:100:100';
  List<String> _sentPages = const [];
  bool _syncingPages = false;
  bool _pagesDirty = false;
  bool _pageSyncFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final callAudioActive = VoiceScope.of(context)?.audioActive ?? false;
    final settings =
        GameAudioScope.of(context)
            ?.playerSettings(callAudioActive: callAudioActive) ??
        '100:100:100';
    if (_audio == settings) return;
    _audio = settings;
    _send('audio', settings);
  }

  @override
  void didUpdateWidget(LoveGameView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pageSyncFailed ||
        widget.match != oldWidget.match ||
        !listEquals(widget.matchPages, oldWidget.matchPages)) {
      _syncMatch();
    }
    if (widget.opponentName != oldWidget.opponentName) {
      _send('opponentName', widget.opponentName ?? '');
    }
    if (widget.paused != oldWidget.paused) {
      _send(
        'pause',
        widget.paused ||
            WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed,
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _send('pause', widget.paused || state != AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed && _pageSyncFailed) _syncMatch();
  }

  Future<bool> hasAdvancedSettings() async {
    try {
      return await _channel?.invokeMethod<bool>('hasAdvancedSettings') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  void openAdvancedSettings() => _send('openAdvancedSettings', true);

  Future<String?> instructions() async {
    try {
      return await _channel?.invokeMethod<String>('instructions');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> leave({required bool quit}) async {
    await _channel?.invokeMethod<void>('leave', quit);
  }

  void _syncMatch() {
    final match = widget.match;
    final channel = _channel;
    if (match == null || channel == null) return;
    if (widget.matchPages == null) {
      _send('match', match);
      return;
    }
    _pagesDirty = true;
    if (!_syncingPages) unawaited(_syncTurnPages(channel));
  }

  Future<void> _syncTurnPages(MethodChannel channel) async {
    _syncingPages = true;
    try {
      while (mounted && _channel == channel && _pagesDirty) {
        _pagesDirty = false;
        final pages = widget.matchPages!;
        final head = '${widget.match}:${pages.length}';
        final retry = !_pageSyncFailed;
        try {
          await channel.invokeMethod<void>('discardMatchPages');
          for (var i = 0; i < pages.length; i++) {
            if (_pageSyncFailed ||
                i >= _sentPages.length ||
                _sentPages[i] != pages[i]) {
              await channel.invokeMethod<void>('matchPage', [i, pages[i]]);
            }
          }
          await channel.invokeMethod<void>('matchHead', head);
          if (_channel == channel) {
            _sentPages = pages;
            _pageSyncFailed = false;
          }
        } on PlatformException {
          _pageSyncFailed = true;
          _pagesDirty = _pagesDirty || retry;
        } on MissingPluginException {
          _pageSyncFailed = true;
          _pagesDirty = _pagesDirty || retry;
        }
      }
    } finally {
      _syncingPages = false;
      if (mounted && _pagesDirty && _channel != channel) _syncMatch();
    }
  }

  void _send(String method, Object argument) {
    final channel = _channel;
    if (channel != null)
      unawaited(
        channel
            .invokeMethod<void>(method, argument)
            .onError<PlatformException>((_, _) {})
            .onError<MissingPluginException>((_, _) {}),
      );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return const Center(
        child: Text('This LÖVE player is available on Android.'),
      );
    }
    return AndroidView(
      viewType: 'io.zompa.love',
      creationParams: {
        ...widget.reference,
        'mode': widget.mode,
        'fresh': widget.fresh,
        'audio': _audio,
        if (widget.opponentName case final name?) 'opponentName': name,
      },
      creationParamsCodec: const StandardMessageCodec(),
      gestureRecognizers: {
        Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new),
      },
      onPlatformViewCreated: (id) {
        if (!mounted) return;
        final channel = MethodChannel('io.zompa.love/$id');
        _channel = channel;
        _sentPages = const [];
        _pageSyncFailed = false;
        channel.setMethodCallHandler((call) async {
          if (mounted && !widget.paused && call.method == 'finalAction' &&
              (call.arguments == 'quit' || call.arguments == 'new')) {
            widget.onFinalAction?.call(call.arguments as String);
          }
          if (mounted &&
              !widget.paused &&
              call.method == 'move' &&
              call.arguments is int) {
            widget.onMove?.call(call.arguments as int);
          }
          if (mounted &&
              !widget.paused &&
              call.method == 'turn' &&
              call.arguments is String) {
            widget.onTurn?.call(call.arguments as String);
          }
        });
        _syncMatch();
        _send('audio', _audio);
        final lifecycle = WidgetsBinding.instance.lifecycleState;
        if (lifecycle != null) didChangeAppLifecycleState(lifecycle);
      },
    );
  }
}
