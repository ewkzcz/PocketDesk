/**
 * 分享：通过系统分享面板发出文件或文字。
 */
library;

import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart' show appBuildName;
import 'package:share_plus/share_plus.dart';

/** 当前 App 版本，取构建时 pubspec 里的版本号 */
String get appVersion => appBuildName ?? '1.0.41';

Rect? _iosShareOrigin() => Platform.isIOS ? const Rect.fromLTWH(0, 0, 1, 1) : null;

/** shareFile：分享本机文件 */
Future<void> shareFile(String path, {String title = '', Rect? origin}) => SharePlus.instance.share(
      ShareParams(
        files: [XFile(path)],
        title: title.isEmpty ? null : title,
        sharePositionOrigin: origin ?? _iosShareOrigin(),
      ),
    );

/** shareText：分享文字 */
Future<void> shareText(String text, {Rect? origin}) => SharePlus.instance.share(
      ShareParams(
        text: text,
        sharePositionOrigin: origin ?? _iosShareOrigin(),
      ),
    );
