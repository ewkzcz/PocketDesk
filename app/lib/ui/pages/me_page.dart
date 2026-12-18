/**
 * 我：当前电脑卡片（在线状态、连接方式、延迟）、配对新电脑、工作空间、异地连接、手机工作空间、传输设置、安全设置、外观、日志导出、关于。
 */
library;

import '../../l10n/app_locale.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_log.dart';
import '../../core/app_state.dart';
import '../../core/settings.dart';
import '../../net/api.dart';
import '../../net/events.dart';
import '../avatars.dart';
import '../share.dart';
import '../styles.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'appearance_page.dart';
import 'document_ai_page.dart';
import 'pair_page.dart';
import 'places.dart';
import 'settings_pages.dart';

/**
 * MePage：我
 */
class MePage extends StatelessWidget {
  const MePage({super.key});

  /**
   * _exportLogs：导出日志
   *
   * 处理流程：
   * 1、选择导出手机日志或电脑日志
   * 2、生成文件后通过系统分享发出
   */
  Future<void> _exportLogs(BuildContext context) async {
    final app = context.read<AppState>();
    // 1、选择
    final i = await actionSheet(context, [
      SheetAction(pdTr('导出手机日志'), icon: LucideIcons.smartphone300),
      if (app.scope != null) SheetAction(pdTr('导出电脑日志'), icon: LucideIcons.laptop300),
    ], title: pdTr('日志已去除令牌等敏感信息'));
    if (i == null || !context.mounted) return;
    // 2、生成并分享
    try {
      await app.paths.temp.create(recursive: true);
      if (i == 0) {
        final log = AppLog.instance;
        if (log == null) return;
        final f = await log.export(app.paths.temp, header: 'PocketDesk $appVersion · ${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
        await shareFile(f.path, title: pdTr('手机日志'));
      } else {
        if (context.mounted) toast(context, pdTr('正在打包电脑日志…'));
        final bytes = await app.scope!.conn.api.exportLogs();
        final f = File('${app.paths.temp.path}${Platform.pathSeparator}pocketdesk-desktop-logs.zip');
        await f.writeAsBytes(bytes);
        await shareFile(f.path, title: pdTr('电脑日志'));
      }
    } on ApiException catch (e) {
      if (context.mounted) toast(context, e.message);
    } catch (e) {
      if (context.mounted) toast(context, pdTr('导出失败'));
      AppLog.e('logs', e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettings>();
    final app = context.watch<AppState>();
    return Scaffold(
      appBar: PdBar(title: pdTr('我')),
      body: ListView(padding: const EdgeInsets.only(top: 12), children: [
        const _ProfileCard(),
        _HostCard(scope: app.scope),
        PdGroup(children: [
          PdCell(icon: LucideIcons.scanLine300, tint: PdTint.transfer, title: pdTr('配对新电脑'), onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PairPage()))),
        ]),
        PdGroup(children: [
          PdCell(icon: LucideIcons.folderTree300, tint: PdTint.workspace, title: pdTr('工作空间'), onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const WorkspacesPage()))),
          PdCell(icon: LucideIcons.globe300, tint: PdTint.remote, title: pdTr('异地连接'), onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RemotePage()))),
          PdCell(icon: LucideIcons.smartphone300, tint: PdTint.phone, title: pdTr('手机工作空间'), onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PhoneSpacePage()))),
          PdCell(icon: LucideIcons.arrowUpDown300, tint: PdTint.transfer, title: pdTr('传输设置'), onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TransferSettingsPage()))),
          PdCell(icon: LucideIcons.shieldCheck300, tint: PdTint.security, title: pdTr('安全设置'), onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SecuritySettingsPage()))),
          PdCell(icon: LucideIcons.messagesSquare300, tint: PdTint.look, title: pdTr('AI 配置'), onTap: () {
            final connection = app.scope?.conn;
            Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => DocumentAIPage(api: connection?.hasApi == true ? connection!.api : null)));
          }),
          PdCell(icon: LucideIcons.palette300, tint: PdTint.look, title: pdTr('外观'), value: '${pdTr(PdThemes.byId(settings.styleId).name)} · ${settings.themeLabel}', onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AppearancePage()))),
        ]),
        PdGroup(children: [
          PdCell(icon: LucideIcons.fileText300, tint: PdTint.logs, title: pdTr('日志导出'), onTap: () => _exportLogs(context)),
          PdCell(icon: LucideIcons.info300, tint: PdTint.about, title: pdTr('关于'), value: 'v$appVersion', onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AboutPage()))),
        ]),
      ]),
    );
  }
}

/**
 * _ProfileCard：我的头像与昵称，点击更换头像
 */
class _ProfileCard extends StatelessWidget {
  const _ProfileCard();

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final s = context.watch<AppSettings>();
    final hero = st.heroGradient;
    final fg = hero != null && st.barFilled ? Colors.white : c.text;
    return Container(
      margin: EdgeInsets.fromLTRB(st.inset ? 14 : 0, 0, st.inset ? 14 : 0, 12),
      decoration: st.inset ? st.card(c).copyWith(gradient: hero != null && st.barFilled ? LinearGradient(colors: hero) : null) : BoxDecoration(color: c.card, gradient: hero != null && st.barFilled ? LinearGradient(colors: hero) : null),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => pickAvatar(context, key: 'me', title: pdTr('设置我的头像')),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              const MyAvatar(size: 64),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.nickname.isEmpty ? 'PocketDesk' : s.nickname, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: fg, fontFamily: st.titleFont?.first, fontFamilyFallback: st.titleFont)),
                  const SizedBox(height: 4),
                  Text(pdTr('点击更换头像'), style: TextStyle(fontSize: PdFont.time, color: fg.withValues(alpha: 0.65))),
                ]),
              ),
              Icon(LucideIcons.chevronRight300, size: 18, color: fg.withValues(alpha: 0.5)),
            ]),
          ),
        ),
      ),
    );
  }
}

/**
 * _HostCard：当前电脑卡片
 */
class _HostCard extends StatelessWidget {
  const _HostCard({required this.scope});

  final HostScope? scope;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final s = scope;
    void open() => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ComputersPage()));
    Widget card(String name, Widget status) => Container(
          margin: EdgeInsets.fromLTRB(st.inset ? 14 : 0, 0, st.inset ? 14 : 0, 16),
          decoration: st.inset ? st.card(c) : BoxDecoration(color: c.card),
          clipBehavior: Clip.antiAlias,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: open,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: c.tool,
                      borderRadius: BorderRadius.circular(st.smallRadius + 2),
                      border: Border.all(color: c.divider, width: 0.8),
                    ),
                    child: Icon(LucideIcons.laptop300, size: 22, color: c.text2),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: PdFont.listTitle, color: c.text, fontWeight: FontWeight.w500)),
                      const SizedBox(height: 4),
                      status,
                    ]),
                  ),
                  Icon(LucideIcons.chevronRight300, size: 18, color: c.text4),
                ]),
              ),
            ),
          ),
        );
    if (s == null) return card(pdTr('未连接电脑'), Text(pdTr('点击管理已配对的电脑'), style: TextStyle(fontSize: PdFont.time, color: c.text3)));
    return ListenableBuilder(
      listenable: s.conn,
      builder: (context, _) {
        final conn = s.conn;
        final online = conn.online;
        final connecting = conn.probing || conn.link == LinkState.connecting;
        final text = online ? pdTr('在线 · ZX0XZ · ZX1XZms', [conn.kindLabel, conn.latency.inMilliseconds]) : (connecting ? pdTr('连接中…') : pdTr('离线'));
        final color = online ? c.accent : c.text3;
        return card(
          conn.status?.name.isNotEmpty == true ? conn.status!.name : s.host.name,
          Row(children: [
            Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 4),
            Flexible(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: PdFont.time, color: color))),
          ]),
        );
      },
    );
  }
}
