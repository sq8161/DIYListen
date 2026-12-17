// 文件名：music_wall.dart。功能：从当前可见歌曲生成专辑墙和歌手墙。用途：按现有排序浏览、进入分组和播放，不改动媒体库规则。
import 'package:material_ui/material_ui.dart';
import 'catalog.dart';

enum BrowseView { list, albums, artists }

// 空名字作为独立的分组键，避免和用户实际命名为“未知歌手”的标签混合。
Map<String, List<Track>> groupTracks(List<Track> tracks, BrowseView view) {
  final groups = <String, List<Track>>{};
  for (final song in tracks) {
    final names = view == BrowseView.artists
        ? artistsOf(song.artist)
        : [song.album.trim()];
    for (final name in names.isEmpty ? [''] : names) {
      (groups[name] ??= []).add(song);
    }
  }
  return groups;
}

// 缺少标签时仍可浏览、播放和进入编辑页。
String groupTitle(String name, BrowseView view) => name.isNotEmpty
    ? name
    : view == BrowseView.artists
    ? '未知歌手'
    : '未知专辑';

class MusicWall extends StatelessWidget {
  final BrowseView view;
  final Map<String, List<Track>> groups;
  final ResourceIndex covers;
  final Widget Function(Track, double) cover;
  final ValueChanged<String> open;
  final ValueChanged<List<Track>> play;

  // 由表格提供已筛选的歌曲及统一封面组件，避免建立第二套缓存。
  const MusicWall({
    super.key,
    required this.groups,
    required this.view,
    required this.covers,
    required this.cover,
    required this.open,
    required this.play,
  });

  // 仅构建可见卡片，标题和数量在封面之外展示，保证浅色封面上的可读性。
  @override
  Widget build(BuildContext context) {
    if (groups.isEmpty) return const Center(child: Text('没有匹配的歌曲'));
    final entries = groups.entries.toList();
    final artist = view == BrowseView.artists;
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, bounds) {
        final columns = (bounds.maxWidth / 164).floor().clamp(1, 12);
        final extent = (bounds.maxWidth - 16 * (columns - 1)) / columns;
        return GridView.builder(
          key: PageStorageKey((key, view)),
          padding: const EdgeInsets.symmetric(vertical: 12),
          itemCount: entries.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: extent + 68,
            crossAxisSpacing: 16,
            mainAxisSpacing: 10,
          ),
          itemBuilder: (context, index) {
            final entry = entries[index];
            final songs = entry.value;
            final title = groupTitle(entry.key, view);
            final sample = songs.firstWhere((track) {
              final binding = track.cover(covers);
              return binding.file != null || binding.reason == '内嵌封面';
            }, orElse: () => songs.first);
            final artists = songs
                .map((track) => track.artist)
                .where(hasName)
                .toSet();
            final subtitle = artist || artists.isEmpty
                ? '${songs.length}首'
                : '${songs.length}首 · ${artists.length == 1 ? artists.first : "群星"}';
            return Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => open(entry.key),
                child: Column(
                  children: [
                    Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(
                            artist ? extent : 14,
                          ),
                          child: ColoredBox(
                            color: colors.surfaceContainerHigh,
                            child: SizedBox.square(
                              dimension: extent,
                              child: cover(sample, extent),
                            ),
                          ),
                        ),
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: IconButton.filled(
                            tooltip: '播放$title',
                            onPressed: () => play(songs),
                            icon: const Icon(Icons.play_arrow_rounded),
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}
