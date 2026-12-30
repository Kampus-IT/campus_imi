import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'dart:convert';
import '../theme/app_theme.dart';

class UserAvatar extends StatefulWidget {
  final String? userId;
  final Map<String, dynamic>? customUserData;
  final double size;
  final IconData icon;
  final Color? backgroundColor;

  const UserAvatar({
    super.key,
    this.userId,
    this.customUserData,
    required this.size,
    this.icon = Icons.person,
    this.backgroundColor,
  });

  @override
  State<UserAvatar> createState() => _UserAvatarState();
}

class _UserAvatarState extends State<UserAvatar> {
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _stream;
  String? _lastBase64;
  MemoryImage? _memoryImage;

  void _bindUser() {
    final uid = widget.userId;
    _stream = widget.customUserData == null && uid != null && uid.isNotEmpty
        ? FirebaseFirestore.instance.collection('users').doc(uid).snapshots()
        : null;
  }

  @override
  void initState() {
    super.initState();
    _bindUser();
  }

  @override
  void didUpdateWidget(covariant UserAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId ||
        (oldWidget.customUserData == null) != (widget.customUserData == null)) {
      _bindUser();
      _lastBase64 = null;
      _memoryImage = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.customUserData != null) {
      return _buildAvatar(context, widget.customUserData!);
    }
    if (_stream != null) {
      return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        key: ValueKey(widget.userId),
        stream: _stream,
        builder: (context, snapshot) {
          final data = snapshot.data?.data();
          return data == null ? _buildPlaceholder(context) : _buildAvatar(context, data);
        },
      );
    }
    return _buildPlaceholder(context);
  }

  Widget _buildAvatar(BuildContext context, Map<String, dynamic> data) {
    final theme = Theme.of(context);
    ImageProvider? imageProvider;

    // ✅ 1. Ищем ссылку на картинку (проверяем все возможные варианты имен)
    final photoUrl = data['photoUrl'] ?? data['avatarUrl'] ?? data['imageUrl'] ?? '';

    if (photoUrl is String && photoUrl.startsWith('http')) {
      imageProvider = NetworkImage(photoUrl);
    } else {
      // ✅ 2. Если ссылки нет, ищем Base64 (тоже во всех полях)
      final base64String = data['photoBase64'] ?? data['imageBase64'] ?? data['avatarBase64'] ?? '';

      if (base64String is String && base64String.isNotEmpty) {
        if (_lastBase64 != base64String) {
          _lastBase64 = base64String;
          try {
            _memoryImage = MemoryImage(base64Decode(base64String));
          } catch (_) {
            _memoryImage = null;
          }
        }
        imageProvider = _memoryImage;
      }
    }

    // ✅ 3. Если картинки нет, берем имя и рисуем инициал
    if (imageProvider == null) {
      final name = data['name'] ?? data['fullName'] ?? '';
      final initial = name.isNotEmpty ? name[0].toUpperCase() : null;

      final bgColor = widget.backgroundColor ?? theme.colorScheme.primary.withValues(alpha: 0.1);
      final textColor = widget.backgroundColor != null ? Colors.white : theme.colorScheme.primary;

      if (initial != null) {
        return Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(shape: BoxShape.circle, color: bgColor),
          alignment: Alignment.center,
          child: Text(
            initial,
            style: TextStyle(
              fontSize: widget.size * 0.45,
              fontWeight: FontWeight.bold,
              color: textColor,
            ),
          ),
        );
      }
      // Если даже имени нет — показываем иконку
      return _buildPlaceholder(context);
    }

    // Если картинка нашлась - показываем её
    final bgColor = widget.backgroundColor ?? theme.colorScheme.primary.withValues(alpha: 0.1);
    return Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: bgColor,
        image: DecorationImage(image: imageProvider, fit: BoxFit.cover),
      ),
    );
  }

  Widget _buildPlaceholder(BuildContext context) {
    final theme = Theme.of(context);
    final bgColor = widget.backgroundColor ?? theme.colorScheme.primary.withValues(alpha: 0.1);
    final iconColor = widget.backgroundColor != null ? Colors.white : theme.colorScheme.primary;

    return Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(shape: BoxShape.circle, color: bgColor),
      child: Icon(widget.icon, size: widget.size * 0.6, color: iconColor),
    );
  }
}