import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:muzo/services/storage_service.dart';

/// Renders the user's chosen avatar (local photo > preset > default asset).
class UserAvatar extends StatelessWidget {
  const UserAvatar({
    super.key,
    required this.storage,
    this.size = 34,
    this.borderRadius,
  });

  final StorageService storage;
  final double size;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final localPhoto = storage.profilePhotoPath;
    final preset = storage.profileAvatarPreset;
    final radius = borderRadius ?? BorderRadius.circular(size / 2);

    Widget image;
    if (localPhoto != null && File(localPhoto).existsSync()) {
      image = Image.file(File(localPhoto), width: size, height: size, fit: BoxFit.cover);
    } else if (preset != null && preset.isNotEmpty) {
      image = CachedNetworkImage(
        imageUrl: preset,
        width: size,
        height: size,
        fit: BoxFit.cover,
        placeholder: (_, __) => Image.asset('assets/covers/app_icon.png', width: size, height: size, fit: BoxFit.cover),
        errorWidget: (_, __, ___) => Image.asset('assets/covers/app_icon.png', width: size, height: size, fit: BoxFit.cover),
      );
    } else {
      image = Image.asset('assets/covers/app_icon.png', width: size, height: size, fit: BoxFit.cover);
    }

    return ClipRRect(borderRadius: radius, child: image);
  }
}
