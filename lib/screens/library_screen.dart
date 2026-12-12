import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:muzo/l10n/app_localizations.dart';
import 'package:muzo/services/storage_service.dart';
import 'package:muzo/models/user_data.dart';
import 'package:muzo/widgets/artist_tile.dart';
import 'package:muzo/widgets/library_tile.dart';
import 'package:muzo/screens/playlist_details_screen.dart';
import 'package:muzo/providers/download_provider.dart';
import 'package:muzo/screens/history_screen.dart';import 'package:muzo/widgets/app_alert_dialog.dart';
import 'package:muzo/utils/page_routes.dart';
import 'package:muzo/providers/navigation_provider.dart';
import 'package:muzo/screens/user_tracks_screen.dart';
import 'package:muzo/screens/auth_screen.dart';
import 'package:muzo/services/auth_service.dart';
import 'package:muzo/widgets/spotify_spinner.dart';

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {

  @override
  Widget build(BuildContext context) {
    final storage = ref.watch(storageServiceProvider);
    ref.watch(downloadProvider); // Trigger rebuild on download state changes

    return Scaffold(
      backgroundColor: Colors.transparent, // Inherit GlobalBackground
      body: SafeArea(
        bottom: false,
        child: NestedScrollView(
          headerSliverBuilder: (context, innerBoxIsScrolled) => [
            _buildAppBar(context, storage),
            _buildFilterBar(),
          ],
          body: _buildLibraryList(context, storage),
        ),
      ),
    );
  }

  Widget _buildAppBar(BuildContext context, StorageService storage) {
    final l10n = AppLocalizations.of(context);
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Row(
          children: [
            // User Avatar
            ValueListenableBuilder(
              valueListenable: storage.userAvatarListenable,
              builder: (context, box, _) {
                final avatarUrl = storage.avatarUrl;
                final cachedSvg = storage.getUserAvatar();
                final isSvg = avatarUrl == null ||
                    avatarUrl.contains('.svg') ||
                    avatarUrl.contains('dicebear');
                return Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.15),
                      width: 1.0,
                    ),
                  ),
                  child: CircleAvatar(
                    radius: 16,
                    backgroundColor: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.1),
                    child: ClipOval(
                      child: Builder(
                        builder: (context) {
                          final localPhoto = storage.profilePhotoPath;
                          if (localPhoto != null && File(localPhoto).existsSync()) {
                            return Image.file(
                              File(localPhoto),
                              height: 32,
                              width: 32,
                              fit: BoxFit.cover,
                            );
                          }
                          final preset = storage.profileAvatarPreset;
                          if (preset != null && preset.isNotEmpty) {
                            return CachedNetworkImage(
                              imageUrl: preset,
                              height: 32, width: 32, fit: BoxFit.cover,
                              errorWidget: (_, __, ___) => Icon(
                                FluentIcons.person_24_regular,
                                color: Theme.of(context).colorScheme.onSurface,
                                size: 20,
                              ),
                            );
                          }
                          if (isSvg && cachedSvg != null) {
                            return SvgPicture.string(cachedSvg, height: 32, width: 32, fit: BoxFit.cover);
                          }
                          if (avatarUrl != null && !isSvg) {
                            return CachedNetworkImage(
                              imageUrl: avatarUrl,
                              height: 32, width: 32, fit: BoxFit.cover,
                              errorWidget: (_, __, ___) => Icon(
                                FluentIcons.person_24_regular,
                                color: Theme.of(context).colorScheme.onSurface,
                                size: 20,
                              ),
                            );
                          }
                          return Icon(
                            FluentIcons.person_24_regular,
                            color: Theme.of(context).colorScheme.onSurface,
                            size: 20,
                          );
                        },
                      ),
                    ),
                  ),
                );
              },
            ),
            const SizedBox(width: 12),
            Text(
              l10n.yourLibrary,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 22,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Spacer(),
            IconButton(
              onPressed: () => _showCreatePlaylistDialog(context, storage),
              icon: Icon(FluentIcons.add_24_regular, color: Theme.of(context).colorScheme.onSurface),
              style: IconButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.05),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar() {
    return SliverToBoxAdapter(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            _buildFilterChip('All'),
            const SizedBox(width: 8),
            _buildFilterChip('Playlists'),
            const SizedBox(width: 8),
            _buildFilterChip('Artists'),
            const SizedBox(width: 8),
            _buildFilterChip('Downloaded'),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterChip(String label) {
    final selectedFilter = ref.watch(libraryFilterProvider);
    final isSelected = selectedFilter == label;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    
    final chipBgColor = isSelected
        ? (isDark ? Colors.white : Colors.black)
        : (isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.05));
    final chipBorderColor = isSelected
        ? Colors.transparent
        : (isDark ? Colors.white.withValues(alpha: 0.08) : Colors.black.withValues(alpha: 0.08));
    final chipTextColor = isSelected
        ? (isDark ? Colors.black : Colors.white)
        : (isDark ? Colors.white : Colors.black);

    return GestureDetector(
      onTap: () {
        if (selectedFilter == label) {
          ref.read(libraryFilterProvider.notifier).state = 'All'; // Toggle off
        } else {
          ref.read(libraryFilterProvider.notifier).state = label;
        }
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: chipBgColor,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: chipBorderColor,
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: chipTextColor,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (isSelected && label != 'All') ...[
                  const SizedBox(width: 4),
                  Icon(
                    CupertinoIcons.xmark,
                    size: 11,
                    color: chipTextColor,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLibraryList(BuildContext context, StorageService storage) {
    ref.watch(libraryFilterProvider); // Watch to trigger rebuild when filter changes
    return ValueListenableBuilder<List<Playlist>>(
      valueListenable: storage.playlistsListenable, // Main driver
      builder: (context, playlists, __) {
        return AnimatedBuilder(
          animation: Listenable.merge([
            storage.favoritesListenable,
            storage.subscriptionsListenable,
            storage.downloadsListenable,
          ]),
          builder: (context, _) {
            final l10n = AppLocalizations.of(context);
            final items = _getLibraryItems(storage);

            if (items.isEmpty) {
              return Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      FluentIcons.library_24_regular,
                      size: 64,
                      color: Colors.grey,
                    ),
                    SizedBox(height: 16),
                    Text(
                      l10n.libraryEmpty,
                      style: TextStyle(color: Colors.grey),
                    ),
                  ],
                ),
              );
            }

            return ListView.builder(
              padding: const EdgeInsets.only(bottom: 120),
              itemCount: items.length,
              itemBuilder: (context, index) => items[index],
            );
          },
        );
      },
    );
  }

  Widget _buildGroupedSystemCard(BuildContext context, StorageService storage) {
    final l10n = AppLocalizations.of(context);
    final list = <Widget>[];

    // 1. Liked Songs
    final favoritesCount = storage.getFavorites().length;
    list.add(
      _buildCompactSystemCell(
        context,
        title: l10n.likedSongs,
        subtitle: l10n.favoritesCountSongs(favoritesCount),
        icon: FluentIcons.heart_24_filled,
        iconBgColor: Colors.pinkAccent,
        onTap: () {
          Navigator.push(
            context,
            SlidePageRoute(
              page: const PlaylistDetailsScreen(
                playlistName: 'Favorites',
                isSystemPlaylist: true,
              ),
            ),
          );
        },
      ),
    );

    // 2. History
    list.add(
      _buildCompactSystemCell(
        context,
        title: l10n.history,
        subtitle: l10n.recentlyPlayed,
        icon: FluentIcons.history_24_filled,
        iconBgColor: Colors.orangeAccent,
        onTap: () {
          Navigator.push(
            context,
            SlidePageRoute(page: const HistoryScreen()),
          );
        },
      ),
    );

    // 3. Downloads
    final downloads = storage.getDownloads();
    final downloadState = ref.read(downloadProvider);
    final isDownloading = downloadState.activeDownloads.isNotEmpty;
    list.add(
      _buildCompactSystemCell(
        context,
        title: l10n.downloads,
        subtitle: l10n.songsCountFiles(downloads.length),
        icon: FluentIcons.arrow_download_24_filled,
        iconBgColor: Colors.blueAccent,
        isLoading: isDownloading,
        onTap: () {
          Navigator.push(
            context,
            SlidePageRoute(
              page: const PlaylistDetailsScreen(
                playlistName: 'Downloads',
                isSystemPlaylist: true,
              ),
            ),
          );
        },
      ),
    );

    // 4. My Uploads
    list.add(
      _buildCompactSystemCell(
        context,
        title: l10n.myUploads,
        subtitle: l10n.uploadAndManage,
        icon: FluentIcons.cloud_arrow_up_24_filled,
        iconBgColor: Colors.teal,
        onTap: () {
          final authService = ref.read(authServiceProvider);
          if (authService.isAuthenticated) {
            Navigator.push(
              context,
              SlidePageRoute(page: const UserTracksScreen()),
            );
          } else {
            _showGuestLoginPrompt(context);
          }
        },
      ),
    );

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.03);
    final cardBorder = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.08);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: cardBorder,
                width: 1.0,
              ),
            ),
            child: Material(
              color: Colors.transparent,
              clipBehavior: Clip.antiAlias,
              borderRadius: BorderRadius.circular(16),
              child: Column(
                children: [
                  for (int i = 0; i < list.length; i++) ...[
                    list[i],
                    if (i < list.length - 1)
                      Divider(
                        height: 1,
                        indent: 60,
                        color: cardBorder,
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGroupedSystemCardForPlaylists(BuildContext context, StorageService storage) {
    final l10n = AppLocalizations.of(context);
    final list = <Widget>[];

    // 1. Liked Songs
    final favoritesCount = storage.getFavorites().length;
    list.add(
      _buildCompactSystemCell(
        context,
        title: l10n.likedSongs,
        subtitle: l10n.favoritesCountSongs(favoritesCount),
        icon: FluentIcons.heart_24_filled,
        iconBgColor: Colors.pinkAccent,
        onTap: () {
          Navigator.push(
            context,
            SlidePageRoute(
              page: const PlaylistDetailsScreen(
                playlistName: 'Favorites',
                isSystemPlaylist: true,
              ),
            ),
          );
        },
      ),
    );

    // 2. History
    list.add(
      _buildCompactSystemCell(
        context,
        title: l10n.history,
        subtitle: l10n.recentlyPlayed,
        icon: FluentIcons.history_24_filled,
        iconBgColor: Colors.orangeAccent,
        onTap: () {
          Navigator.push(
            context,
            SlidePageRoute(page: const HistoryScreen()),
          );
        },
      ),
    );

    // 3. My Uploads
    list.add(
      _buildCompactSystemCell(
        context,
        title: l10n.myUploads,
        subtitle: l10n.uploadAndManage,
        icon: FluentIcons.cloud_arrow_up_24_filled,
        iconBgColor: Colors.teal,
        onTap: () {
          final authService = ref.read(authServiceProvider);
          if (authService.isAuthenticated) {
            Navigator.push(
              context,
              SlidePageRoute(page: const UserTracksScreen()),
            );
          } else {
            _showGuestLoginPrompt(context);
          }
        },
      ),
    );

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.03);
    final cardBorder = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.08);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: cardBorder,
                width: 1.0,
              ),
            ),
            child: Material(
              color: Colors.transparent,
              clipBehavior: Clip.antiAlias,
              borderRadius: BorderRadius.circular(16),
              child: Column(
                children: [
                  for (int i = 0; i < list.length; i++) ...[
                    list[i],
                    if (i < list.length - 1)
                      Divider(
                        height: 1,
                        indent: 60,
                        color: cardBorder,
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGroupedSystemCardForDownloads(BuildContext context, StorageService storage) {
    final l10n = AppLocalizations.of(context);
    final list = <Widget>[];

    // 1. Downloads
    final downloads = storage.getDownloads();
    final downloadState = ref.read(downloadProvider);
    final isDownloading = downloadState.activeDownloads.isNotEmpty;
    list.add(
      _buildCompactSystemCell(
        context,
        title: l10n.downloads,
        subtitle: l10n.songsCountFiles(downloads.length),
        icon: FluentIcons.arrow_download_24_filled,
        iconBgColor: Colors.blueAccent,
        isLoading: isDownloading,
        onTap: () {
          Navigator.push(
            context,
            SlidePageRoute(
              page: const PlaylistDetailsScreen(
                playlistName: 'Downloads',
                isSystemPlaylist: true,
              ),
            ),
          );
        },
      ),
    );

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.03);
    final cardBorder = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.08);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: cardBorder,
                width: 1.0,
              ),
            ),
            child: Material(
              color: Colors.transparent,
              clipBehavior: Clip.antiAlias,
              borderRadius: BorderRadius.circular(16),
              child: Column(
                children: [
                  for (int i = 0; i < list.length; i++) ...[
                    list[i],
                    if (i < list.length - 1)
                      Divider(
                        height: 1,
                        indent: 60,
                        color: cardBorder,
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompactSystemCell(
    BuildContext context, {
    required String title,
    required String subtitle,
    required IconData icon,
    required Color iconBgColor,
    bool isLoading = false,
    required VoidCallback onTap,
  }) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 1),
      onTap: onTap,
      leading: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: iconBgColor,
          borderRadius: BorderRadius.circular(8),
        ),
        child: isLoading
            ? const Padding(
                padding: EdgeInsets.all(8.0),
                child: SpotifySpinner(
                  color: Colors.white,
                  strokeWidth: 2,
                ),
              )
            : Icon(
                icon,
                color: Colors.white,
                size: 18,
              ),
      ),
      title: Text(
        title,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurface,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
          fontSize: 11,
        ),
      ),
      trailing: Icon(
        CupertinoIcons.chevron_right,
        size: 13,
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.25),
      ),
    );
  }

  List<Widget> _getLibraryItems(StorageService storage) {
    final l10n = AppLocalizations.of(context);
    final selectedFilter = ref.read(libraryFilterProvider);
    final List<Widget> list = [];
    final showPlaylists =
        selectedFilter == 'All' || selectedFilter == 'Playlists';
    final showArtists =
        selectedFilter == 'All' || selectedFilter == 'Artists';

    // 1. Grouped System Card Block
    if (selectedFilter == 'All') {
      list.add(_buildGroupedSystemCard(context, storage));
    } else if (selectedFilter == 'Playlists') {
      list.add(_buildGroupedSystemCardForPlaylists(context, storage));
    } else if (selectedFilter == 'Downloaded') {
      list.add(_buildGroupedSystemCardForDownloads(context, storage));
    }

    // 2. Playlists (User)
    if (showPlaylists) {
      final playlists = storage.getPlaylistNames();
      for (final name in playlists) {
        final songs = storage.getPlaylistSongs(name);
        list.add(
          LibraryTile(
            title: name,
            subtitle: l10n.playlistSongsCount(songs.length),
            imageUrl: songs.isNotEmpty && songs.first.thumbnails.isNotEmpty
                ? songs.first.thumbnails.last.url
                : null,
            placeholderIcon: FluentIcons.music_note_2_24_regular,
            onTap: () {
              Navigator.push(
                context,
                SlidePageRoute(page: PlaylistDetailsScreen(playlistName: name)),
              );
            },
            onLongPress: () => _showPlaylistOptions(context, name, storage),
          ),
        );
      }
    }

    // 3. Artists (from History)
    if (showArtists) {
      final history = storage.getHistory();
      final Set<String> processedArtistNames = {};

      for (final song in history) {
        if (song.artists != null) {
          for (final artist in song.artists!) {
            final name = artist.name.trim();
            if (name.isEmpty || name == 'Unknown') continue;
            if (name.contains(',') ||
                name.contains('&') ||
                name.toLowerCase().contains(' feat ') ||
                name.toLowerCase().contains(' ft ')) {
              continue;
            }
            if (!processedArtistNames.contains(name)) {
              processedArtistNames.add(name);
              final artistId = (artist.id != null && artist.id!.isNotEmpty)
                  ? artist.id!
                  : '';
              list.add(
                ArtistTile(artistName: name, artistId: artistId),
              );
            }
          }
        }
      }
    }

    return list;
  }

  void _showCreatePlaylistDialog(BuildContext context, StorageService storage) {
    final l10n = AppLocalizations.of(context);
    final controller = TextEditingController();
    showAppAlertDialog(
      context: context,
      title: l10n.createPlaylist,
      content: Padding(
        padding: const EdgeInsets.only(top: 16.0),
        child: CupertinoTextField(
          controller: controller,
          placeholder: l10n.playlistNameHint,
          placeholderStyle: const TextStyle(color: CupertinoColors.systemGrey),
          style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
          decoration: BoxDecoration(
            color: CupertinoColors.systemGrey6.withValues(alpha: 0.2),
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () { if (context.mounted && Navigator.canPop(context)) Navigator.pop(context); },
          child: Text(l10n.cancel, style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
        ),
        TextButton(
          onPressed: () {
            if (controller.text.isNotEmpty) {
              storage.createPlaylist(controller.text);
              if (context.mounted && Navigator.canPop(context)) Navigator.pop(context);
            }
          },
          child: Text(
            l10n.create,
            style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
          ),
        ),
      ],
    );
  }

  void _showPlaylistOptions(
    BuildContext context,
    String playlistName,
    StorageService storage,
  ) {
    final l10n = AppLocalizations.of(context);
    showAppAlertDialog(
      context: context,
      title: l10n.playlistOptions,
      content: Text('Are you sure you want to delete the playlist "$playlistName"?'),
      actions: [
        TextButton(
          onPressed: () { if (context.mounted && Navigator.canPop(context)) Navigator.pop(context); },
          child: Text(l10n.cancel),
        ),
        TextButton(
          onPressed: () {
            if (context.mounted && Navigator.canPop(context)) Navigator.pop(context);
            storage.deletePlaylist(playlistName);
          },
          child: Text(
            l10n.delete,
            style: TextStyle(color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }

  void _showGuestLoginPrompt(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    showAppAlertDialog(
      context: context,
      title: l10n.signInRequired,
      content: Text(
        'Uploads require a registered account. Sign in or sign up to start uploading your own tracks!',
        style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
      ),
      actions: [
        TextButton(
          onPressed: () { if (context.mounted && Navigator.canPop(context)) Navigator.pop(context); },
          child: Text(l10n.cancel, style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
        ),
        TextButton(
          onPressed: () {
            if (context.mounted && Navigator.canPop(context)) Navigator.pop(context); // Close dialog
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AuthScreen()),
            );
          },
          child: Text(
            l10n.signIn,
            style: TextStyle(
              color: Theme.of(context).primaryColor,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ],
    );
  }
}
