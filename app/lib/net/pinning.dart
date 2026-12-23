/**
 * 证书固定：只信任与配对时一致的电脑证书指纹，任何其他证书一律拒绝。
 */
library;

import 'dart:io';

import 'package:crypto/crypto.dart';

import 'lan_bypass.dart';

/** certFingerprint：证书 DER 的 SHA-256 十六进制小写 */
String certFingerprint(X509Certificate cert) => sha256.convert(cert.der).toString();

/**
 * customPinnedHttpClient：创建禁用系统代理、支持局域网直连绕过 VPN 并按自定义规则校验指纹的 HttpClient
 *
 * 处理流程：
 * 1、禁用环境变量/系统代理（始终 DIRECT），防止局域网和组网地址被送进代理
 * 2、配置连接工厂，手机开启梯子时自动绕过 VPN 直连物理局域网
 * 3、不加载系统根证书，在回调中按 accept 校验服务端证书指纹
 */
HttpClient customPinnedHttpClient({
  required bool Function(String fp) accept,
  void Function(String fp)? onSeen,
  bool Function()? allowProxy,
  Duration timeout = const Duration(seconds: 10),
  Duration idleTimeout = const Duration(seconds: 30),
  int? maxConnectionsPerHost = 8,
}) {
  // 1、空信任列表与指纹回调
  final ctx = SecurityContext(withTrustedRoots: false);
  bool checkCert(X509Certificate cert, String host, int port) {
    final fp = certFingerprint(cert);
    onSeen?.call(fp);
    return accept(fp);
  }

  // 2、按配置决定直连或允许走代理，并配置局域网绕过连接工厂
  final client = HttpClient(context: ctx)
    ..connectionTimeout = timeout
    ..idleTimeout = idleTimeout
    ..findProxy = ((uri) => (allowProxy?.call() ?? LanBypass.allowProxy) ? HttpClient.findProxyFromEnvironment(uri) : 'DIRECT')
    ..connectionFactory = LanBypass.connectionFactory(
      context: ctx,
      onBadCertificate: checkCert,
      allowProxyOverride: allowProxy,
    );
  if (maxConnectionsPerHost != null) {
    client.maxConnectionsPerHost = maxConnectionsPerHost;
  }
  // 3、指纹比对
  client.badCertificateCallback = checkCert;
  return client;
}

/**
 * pinnedHttpClient：创建只接受指定指纹证书的 HttpClient
 */
HttpClient pinnedHttpClient(String fingerprint, {void Function(String fp)? onSeen, Duration timeout = const Duration(seconds: 10)}) {
  final expected = fingerprint.toLowerCase();
  return customPinnedHttpClient(
    accept: (fp) => expected.isNotEmpty && fp == expected,
    onSeen: onSeen,
    timeout: timeout,
  );
}
