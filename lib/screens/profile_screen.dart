import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'package:muzo/services/storage_service.dart';
import 'package:muzo/screens/wrapped_screen.dart';
import 'package:muzo/utils/app_colors.dart';
import 'package:muzo/utils/avatar_presets.dart';
import 'package:muzo/l10n/app_localizations.dart';
import 'package:muzo/widgets/glass_snackbar.dart';

const Color hivefyBgColor = Color(0xFF121212);
const Color hivefyGreen = Color(0xFF1DDA63);

Color _darkerGreen(Color color, {double darkenFactor = 0.18}) {
  final hsl = HSLColor.fromColor(color);
  final newLight = (hsl.lightness - darkenFactor).clamp(0.12, 1.0);
  final newSat = (hsl.saturation + 0.1).clamp(0.0, 1.0);
  return hsl.withLightness(newLight).withSaturation(newSat).toColor();
}

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  bool _isTitleCollapsed = false;
  late ScrollController _scrollController;

  bool _isEditingName = false;
  final TextEditingController _nameController = TextEditingController();

  String _username = 'User';
  File? _profileFile;
  String? _avatarPreset;

  // Load stored data
  Future<void> _loadProfileData() async {
    final storage = ref.read(storageServiceProvider);
    final storedName = storage.username;
    final imagePath = storage.profilePhotoPath;
    final preset = storage.profileAvatarPreset;

    _username = storedName ?? 'User';
    _avatarPreset = preset;
    if (imagePath != null && File(imagePath).existsSync()) {
      _profileFile = File(imagePath);
    } else {
      _profileFile = null;
    }

    if (mounted) setState(() {});
  }

  Future<void> _pickAndStoreImage() async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
        maxWidth: 1024,
      );
      if (picked == null) return;
      if (!mounted) return;
      if (kIsWeb) return;

      final dir = await getApplicationDocumentsDirectory();
      final newPath =
          '${dir.path}/profile_${DateTime.now().millisecondsSinceEpoch}.png';
      final newImage = await File(picked.path).copy(newPath);

      final storage = ref.read(storageServiceProvider);
      final oldPath = storage.profilePhotoPath;
      await storage.setProfilePhotoPath(newImage.path);
      await storage.setProfileAvatarPreset(null);
      if (oldPath != null && File(oldPath).existsSync()) {
        try {
          File(oldPath).deleteSync();
        } catch (_) {}
      }

      if (!mounted) return;
      setState(() {
        _profileFile = newImage;
        _avatarPreset = null;
      });
    } catch (e) {
      debugPrint('Photo pick failed: $e');
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      showGlassSnackBar(context, l10n.cannotLoadPhoto, error: true);
    }
  }

  Future<void> _chooseAvatar() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1A1A1A),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Choisir une photo de profil',
                    style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
                const SizedBox(height: 12),
                Row(
                  children: [
                    TextButton.icon(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await _pickAndStoreImage();
                      },
                      icon: const Icon(Icons.photo_library_outlined, color: hivefyGreen),
                      label: const Text('Galerie', style: TextStyle(color: Colors.white)),
                    ),
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        final storage = ref.read(storageServiceProvider);
                        await storage.setProfileAvatarPreset(null);
                        await storage.setProfilePhotoPath(null);
                        if (!mounted) return;
                        setState(() {
                          _avatarPreset = null;
                          _profileFile = null;
                        });
                      },
                      icon: const Icon(Icons.delete_outline, color: Colors.white70),
                      label: const Text('Retirer', style: TextStyle(color: Colors.white70)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 360,
                  child: GridView.builder(
                    itemCount: kAvatarPresets.length,
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 4,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                    ),
                    itemBuilder: (c, i) {
                      final url = kAvatarPresets[i];
                      final selected = _avatarPreset == url;
                      return GestureDetector(
                        onTap: () async {
                          Navigator.pop(ctx);
                          final storage = ref.read(storageServiceProvider);
                          await storage.setProfileAvatarPreset(url);
                          await storage.setProfilePhotoPath(null);
                          if (!mounted) return;
                          setState(() {
                            _avatarPreset = url;
                            _profileFile = null;
                          });
                        },
                        child: Container(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: selected ? hivefyGreen : Colors.transparent,
                              width: 2.5,
                            ),
                          ),
                          child: ClipOval(
                            child: CachedNetworkImage(
                              imageUrl: url,
                              fit: BoxFit.cover,
                              placeholder: (_, __) => Container(color: const Color(0xFF2A2A2A)),
                              errorWidget: (_, __, ___) => Container(
                                color: const Color(0xFF2A2A2A),
                                child: const Icon(Icons.person, color: Colors.white54),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  void initState() {
    super.initState();
    _scrollController =
        ScrollController()..addListener(() {
          final offset = _scrollController.offset;
          if (offset > 120 && !_isTitleCollapsed) {
            setState(() => _isTitleCollapsed = true);
          } else if (offset <= 120 && _isTitleCollapsed) {
            setState(() => _isTitleCollapsed = false);
          }
        });
    _loadProfileData();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: hivefyBgColor,
      body: CustomScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // --- Collapsible Sliver AppBar ---
          SliverAppBar(
            pinned: true,
            expandedHeight: 160,
            backgroundColor: _darkerGreen(hivefyGreen),
            leading: const BackButton(color: Colors.white),
            flexibleSpace: LayoutBuilder(
              builder: (context, constraints) {
                final minHeight = kToolbarHeight;
                final maxHeight = 160.0;
                final collapsePercent = ((constraints.maxHeight - minHeight) /
                        (maxHeight - minHeight))
                    .clamp(0.0, 1.0);

                return FlexibleSpaceBar(
                  centerTitle: false,
                  titlePadding: EdgeInsets.only(
                    left: _isTitleCollapsed ? 72 : 16,
                    bottom: 16,
                    right: 16,
                  ),
                  title: AnimatedOpacity(
                    duration: const Duration(milliseconds: 200),
                    opacity: _isTitleCollapsed ? 1.0 : 0.0,
                    child: Text(
                      l10n.account,
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 22,
                      ),
                    ),
                  ),
                  background: Container(
                    color: hivefyBgColor,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 16, bottom: 32),
                      child: Align(
                        alignment: Alignment.bottomLeft,
                        child: Opacity(
                          opacity: collapsePercent,
                          child: Text(
                            l10n.account,
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 28,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),

          // --- Username Section ---
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
              child: Row(
                children: [
                  // --- Avatar with edit overlay ---
                  Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.bottomRight,
                    children: [
                      CircleAvatar(
                        radius: 35,
                        backgroundColor: const Color(0xFF2A2A2A),
                        backgroundImage: _profileFile != null
                            ? FileImage(_profileFile!) as ImageProvider
                            : (_avatarPreset != null
                                ? CachedNetworkImageProvider(_avatarPreset!)
                                : const AssetImage('assets/covers/app_icon.png')),
                      ),
                      Positioned(
                        bottom: -3,
                        right: -3,
                        child: GestureDetector(
                          onTap: _chooseAvatar,
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white54,
                                width: .5,
                              ),
                            ),
                            padding: const EdgeInsets.all(6),
                            child: const Icon(
                              Icons.edit,
                              color: Colors.white,
                              size: 16,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 16),

                  // --- Username display / edit field ---
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.username,
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        _isEditingName
                            ? Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: SizedBox(
                                height: 20,
                                child: TextField(
                                  autofocus: true,
                                  onTapOutside:
                                      (_) => FocusScope.of(context).unfocus(),
                                  controller: _nameController,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                    height: 1,
                                  ),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    contentPadding: EdgeInsets.symmetric(
                                      vertical: 6,
                                    ),
                                    enabledBorder: UnderlineInputBorder(
                                      borderSide: BorderSide(
                                        color: Colors.white24,
                                      ),
                                    ),
                                    focusedBorder: UnderlineInputBorder(
                                      borderSide: BorderSide(
                                        color: hivefyGreen,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            )
                            : Text(
                              _username,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                height: 1,
                              ),
                            ),
                      ],
                    ),
                  ),

                  // --- Edit / Save Button ---
                  OutlinedButton(
                    onPressed: () async {
                      if (_isEditingName) {
                        await ref
                            .read(usernameProvider.notifier)
                            .update(_nameController.text);
                        if (!mounted) return;
                        _username = ref.read(usernameProvider);
                        _isEditingName = false;
                        setState(() {});
                      } else {
                        _isEditingName = true;
                        _nameController.text = _username;
                        setState(() {});
                      }
                    },
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Colors.white30),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    child: Text(
                      _isEditingName ? l10n.save : l10n.edit,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // --- Divider ---
          _buildDivider(),

          // --- Plan Section ---
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.yourPlan,
                    style: TextStyle(
                      color: Colors.white70,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 8),

                  // --- Plan (gratuit) ---
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppColors.cardTranslucent,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.music_note, color: hivefyGreen),
                        const SizedBox(width: 12),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.freemium,
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            // SizedBox(height: 4),
                            Text(
                              l10n.forever,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 8),

                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const WrappedScreen()),
                    ),
                    child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: AppColors.cardTranslucent,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.music_note, color: hivefyGreen),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  AppLocalizations.of(context).listeningRecap,
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  AppLocalizations.of(context).wrapped,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(
                            Icons.chevron_right,
                            color: Colors.white38,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SliverToBoxAdapter(child: SizedBox(height: 10)),

          // --- Benefits Section ---
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.snapshotOfBenefits,
                    style: TextStyle(
                      color: Colors.white70,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppColors.cardTranslucent,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      children: [
                        _buildBenefitItem(l10n.adFreeListening),
                        _buildBenefitItem(l10n.downloadOffline),
                        _buildBenefitItem(l10n.highAudioQuality),
                        _buildBenefitItem(l10n.organiseQueue),
                        _buildBenefitItem(l10n.unlimitedSwipes),
                      ],
                    ),
                  ),
                  const SizedBox(height: 100),
                  // OutlinedButton(
                  //   onPressed: () {},
                  //   style: OutlinedButton.styleFrom(
                  //     side: const BorderSide(color: Colors.white30),
                  //     shape: RoundedRectangleBorder(
                  //       borderRadius: BorderRadius.circular(20),
                  //     ),
                  //     padding: const EdgeInsets.symmetric(
                  //       horizontal: 20,
                  //       vertical: 12,
                  //     ),
                  //   ),
                  //   child: const Text(
                  //     "Explore your benefits",
                  //     style: TextStyle(color: Colors.white),
                  //   ),
                  // ),
                  const SizedBox(height: 320),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  SliverToBoxAdapter _buildDivider() {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        child: Divider(color: Colors.white12, thickness: 1),
      ),
    );
  }

  Widget _buildBenefitItem(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          const Icon(Icons.check, color: hivefyGreen, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _nameController.dispose();
    super.dispose();
  }
}
