import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:muzo/l10n/app_localizations.dart';
import 'package:muzo/models/muzo_item.dart';
import 'package:muzo/providers/player_provider.dart';
import 'package:muzo/screens/artist_page_screen.dart';
import 'package:muzo/utils/page_routes.dart';
import 'package:muzo/widgets/brand_badge.dart';
import 'package:muzo/widgets/song_options_menu.dart';

const Color spotifyWhite = Color(0xffFFFFFF);
const Color spotifyBlack = Color(0xff121212);
const Color spotifyDarkGrey = Color(0xff282828);
const Color spotifyLightGrey = Color(0xff777777);

const Color spotifyGreen = Color(0xFF1DDA63);

Widget _chipImage(String source, double size,
    {bool circle = false, IconData placeholderIcon = Icons.music_note}) {
  if (source.isEmpty) {
    final placeholder = Container(
      width: size,
      height: size,
      color: spotifyDarkGrey,
      child: Icon(
        placeholderIcon,
        color: spotifyLightGrey,
        size: size * 0.4,
      ),
    );
    return circle ? ClipOval(child: placeholder) : placeholder;
  }
  final isNetwork = source.startsWith('http');
  final box = SizedBox(
    width: size,
    height: size,
    child: isNetwork
        ? CachedNetworkImage(
            imageUrl: source,
            fit: BoxFit.cover,
            width: size,
            height: size,
            placeholder: (c, u) => Container(
              width: size,
              height: size,
              color: spotifyDarkGrey,
            ),
            errorWidget: (c, u, e) => Container(
              width: size,
              height: size,
              color: spotifyDarkGrey,
              child: Icon(
                placeholderIcon,
                color: spotifyLightGrey,
                size: size * 0.4,
              ),
            ),
          )
        : Image.asset(
            source,
            width: size,
            height: size,
            fit: BoxFit.cover,
          ),
  );
  if (circle) return ClipOval(child: box);
  // The brand mark every Home row carries, now on EVERY song artwork in the
  // app — album, artist, category, playlists — scaled to the chip so it stays
  // a corner mark instead of a watermark. No badge on avatars: a circle reads
  // as a person, not a cover.
  if (!isNetwork) return box;
  return BrandBadged(
    imageUrl: source,
    badgeSize: (size * 0.34).clamp(9.0, 22.0),
    inset: 3,
    opacity: 0.9,
    child: box,
  );
}

class SpotifySongChip extends ConsumerWidget {
  final String imageUrl;
  final String songTitle;
  final String singerName;
  final double size;
  final bool isDeletable;
  final VoidCallback? onTap;
  final VoidCallback? onDelete;
  final VoidCallback? onSingerTap;

  /// The song's video id. When it matches the currently playing track, the
  /// title is highlighted in green (Spotify-style now-playing indicator).
  final String? videoId;

  /// When true, shows the "E" explicit-content badge next to the artist name.
  final bool isExplicit;

  /// The full MuzoItem for this song — used to open the options menu.
  final MuzoItem? result;

  /// When true, the song is already downloaded for offline playback: a small
  /// green download badge is shown next to the title so the state stays
  /// visible on the artist page and in search results.
  final bool downloaded;

  const SpotifySongChip({
    super.key,
    required this.imageUrl,
    required this.songTitle,
    required this.singerName,
    this.size = 47,
    this.isDeletable = false,
    this.onTap,
    this.onDelete,
    this.onSingerTap,
    this.videoId,
    this.isExplicit = false,
    this.result,
    this.downloaded = false,
  });

  /// Opens the artist page for [singerName]. Guarded: an empty name (some
  /// feeds carry none) must not push a blank page.
  void _openArtist(BuildContext context) {
    final name = singerName.trim();
    if (name.isEmpty) return;
    HapticFeedback.selectionClick();
    Navigator.of(context).push(
      SlidePageRoute(
        page: ArtistPageScreen(artistName: name),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentId =
        ref.watch(currentMediaItemProvider).valueOrNull?.id;
    final isCurrent = videoId != null && videoId == currentId;
    final titleColor = isCurrent ? spotifyGreen : spotifyWhite;
    // Every song row opens the artist's page when its name is tapped — the
    // one screen that guarantees the full catalogue (100+ titles). Call sites
    // can still override it, but leaving it null used to make the name a dead
    // label on most of the app.
    final singerTap = onSingerTap ?? () => _openArtist(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Row(
                children: [
                  _chipImage(imageUrl, size),
                  const SizedBox(width: 15),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (isCurrent) ...[
                              const Icon(
                                Icons.graphic_eq,
                                color: spotifyGreen,
                                size: 14,
                              ),
                              const SizedBox(width: 6),
                            ],
                            Expanded(
                              child: Text(
                                songTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  color: downloaded
                                      ? spotifyGreen
                                      : titleColor,
                                ),
                              ),
                            ),
                            if (downloaded) ...[
                              const SizedBox(width: 6),
                              const Icon(
                                Icons.arrow_downward,
                                color: spotifyGreen,
                                size: 13,
                              ),
                            ],
                          ],
                        ),
                        Row(
                          children: [
                            if (isExplicit) ...[
                              Stack(
                                alignment: Alignment.center,
                                children: [
                                  Container(
                                    height: 13,
                                    width: 13,
                                    decoration: const BoxDecoration(
                                      color: Color(0xffC4C4C4),
                                      borderRadius: BorderRadius.all(
                                        Radius.circular(3),
                                      ),
                                    ),
                                  ),
                                  const Text(
                                    "E",
                                    style: TextStyle(
                                      fontSize: 8,
                                      color: spotifyBlack,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(width: 5),
                            ],
                            Expanded(
                              child: GestureDetector(
                                // Only taps directly on the artist-name text
                                // navigate; the rest of the row plays the song.
                                behavior: HitTestBehavior.translucent,
                                onTap: singerTap,
                                child: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        AppLocalizations.of(context)
                                            .songDotArtist(singerName),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          color: spotifyLightGrey,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Visibility(
              visible: isDeletable,
              child: GestureDetector(
                onTap: onDelete,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(
                    Icons.close,
                    color: spotifyLightGrey,
                    size: 14,
                  ),
                ),
              ),
            ),
            if (result != null)
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () {
                  HapticFeedback.selectionClick();
                  SongOptionsMenu.show(ref, result!);
                },
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(
                    Icons.more_vert,
                    color: spotifyLightGrey,
                    size: 18,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class SpotifyArtistChip extends StatelessWidget {
  final String imageUrl;
  final String name;
  final double radius;
  final bool isDeletable;
  final VoidCallback? onTap;
  final VoidCallback? onDelete;

  const SpotifyArtistChip({
    super.key,
    required this.imageUrl,
    required this.name,
    this.radius = 35,
    this.isDeletable = false,
    this.onTap,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Row(
                children: [
                  _chipImage(imageUrl, radius * 2, circle: true),
                  const SizedBox(width: 15),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            color: spotifyWhite,
                          ),
                        ),
                        Text(
                          AppLocalizations.of(context).artistType,
                          style: const TextStyle(
                            fontSize: 13,
                            color: spotifyLightGrey,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Visibility(
              visible: isDeletable,
              child: GestureDetector(
                onTap: onDelete,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(
                    Icons.close,
                    color: spotifyLightGrey,
                    size: 14,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SpotifyAlbumChip extends StatelessWidget {
  final String imageUrl;
  final String albumName;
  final String artistName;
  final double size;
  final bool isDeletable;
  final VoidCallback? onTap;
  final VoidCallback? onDelete;

  const SpotifyAlbumChip({
    super.key,
    required this.imageUrl,
    required this.albumName,
    required this.artistName,
    this.size = 65,
    this.isDeletable = false,
    this.onTap,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Row(
                children: [
                  _chipImage(imageUrl, size),
                  const SizedBox(width: 15),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          albumName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            color: spotifyWhite,
                          ),
                        ),
                        Text(
                          artistName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: spotifyLightGrey,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Visibility(
              visible: isDeletable,
              child: GestureDetector(
                onTap: onDelete,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(
                    Icons.close,
                    color: spotifyLightGrey,
                    size: 14,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
