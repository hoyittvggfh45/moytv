// 演员库移植垫片：鸿蒙视界整页播放器门面在演员库里只作
// 内嵌面全屏借用页（单集直链 + 起播位置 + 退出回读历史）。
// 魔蚁侧用演员库内嵌播放器同核（NativePlayer）做全屏页：
// contentLoader 取直链、ActressInlinePlayer 播、进度按
// bookId 落 PlayerHistory，退出后外层回读续播，口径一致。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../actress/actress_inline_player.dart';
import '../models/media_item.dart' show Chapter;
import '../services/cultivation.dart' show CultivationCategory;
import '../services/library_store.dart' show LibraryStore;
import '../services/native_player.dart' show NativePlayer;
import '../services/player_history.dart' show PlayerHistory;

class KernelPlayerPage extends StatefulWidget {
  const KernelPlayerPage({
    super.key,
    required this.bookId,
    this.kind = 'video',
    required this.title,
    this.cover = '',
    required this.eps,
    required this.startIndex,
    this.startPosition,
    this.contentLoader,
    this.playerFactory,
    this.shortSeries = false,
    this.cultivationCategory = CultivationCategory.video,
    this.openFullScreen = false,
    this.popOnFullscreenExit = false,
  });

  final String bookId;
  final String kind;
  final String title;
  final String cover;
  final List<Chapter> eps;
  final int startIndex;
  final Duration? startPosition;
  final Future<Map<String, dynamic>> Function(Chapter)? contentLoader;
  final NativePlayer Function()? playerFactory;
  final bool shortSeries;
  final CultivationCategory cultivationCategory;
  final bool openFullScreen;
  final bool popOnFullscreenExit;

  @override
  State<KernelPlayerPage> createState() => _KernelPlayerPageState();
}

class _KernelPlayerPageState extends State<KernelPlayerPage> {
  String? _url;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.openFullScreen) {
      unawaited(
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
      );
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    if (widget.openFullScreen) {
      unawaited(
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
        ]),
      );
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final loader = widget.contentLoader;
      if (loader == null || widget.eps.isEmpty) {
        throw StateError('这条没有可播地址');
      }
      final index = widget.startIndex.clamp(0, widget.eps.length - 1);
      final payload = await loader(widget.eps[index]);
      final url = '${payload['video_url'] ?? payload['main_url'] ?? ''}'.trim();
      if (url.isEmpty) throw StateError('这条没有可播地址');
      if (!mounted) return;
      setState(() => _url = url);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    }
  }

  void _saveProgress(Duration position, Duration duration) {
    final durationMs = duration.inMilliseconds;
    final positionMs = position.inMilliseconds.clamp(
      0,
      durationMs > 0 ? durationMs : position.inMilliseconds,
    );
    unawaited(
      PlayerHistory(LibraryStore.instance).save({
        'id': widget.bookId,
        'kind': widget.kind,
        'title': widget.title,
        'bookId': widget.bookId,
        'seriesId': widget.bookId,
        'episodeId': widget.eps.isEmpty
            ? widget.bookId
            : widget.eps[widget.startIndex.clamp(0, widget.eps.length - 1)]
                  .itemId,
        'chapterId': widget.bookId,
        'episode': widget.startIndex,
        'progress': durationMs > 0 ? positionMs / durationMs : 0.0,
        'position': positionMs / 1000,
        'duration': durationMs / 1000,
        'maxScroll': durationMs / 1000,
        'cover': widget.cover,
        'time': DateTime.now().millisecondsSinceEpoch,
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final url = _url;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (url != null)
            ActressInlinePlayer(
              url: url,
              poster: widget.cover,
              title: widget.title,
              playerFactory: widget.playerFactory,
              startPosition: widget.startPosition,
              onProgressReport: _saveProgress,
            )
          else
            Center(
              child: _error == null
                  ? const CircularProgressIndicator(color: Colors.white70)
                  : Text(
                      _error!,
                      style: const TextStyle(color: Colors.white70),
                    ),
            ),
          Positioned(
            top: 8,
            left: 8,
            child: SafeArea(
              child: IconButton(
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
