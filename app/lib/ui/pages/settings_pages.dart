/**
 * 设置页：传输设置（含文件保存位置）、安全设置、已配对电脑管理、关于。
 */
library;

import '../../l10n/app_locale.dart';
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/auth_gate.dart';
import '../../core/connection.dart';
import '../../core/phone_space.dart';
import '../../core/settings.dart';
import '../../net/api.dart';
import '../../net/events.dart';
import '../share.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'pair_page.dart';
import 'places.dart';

/**
 * TransferSettingsPage：传输设置
 */
class TransferSettingsPage extends StatelessWidget {
  const TransferSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSettings>();
    final app = context.read<AppState>();
    final c = context.pd;
    void changed() => app.settingsChanged();
    return Scaffold(
      appBar: PdBar(title: pdTr('传输设置')),
      body: ListView(padding: const EdgeInsets.only(top: 16), children: [
        PdGroup(
          footer: pdTr('移动网络或省电模式下，单个文件自动降为单路传输。'),
          children: [
            PdCell(title: pdTr('仅在 Wi-Fi 下传输'), trailing: Switch(value: s.wifiOnly, onChanged: (v) {
              s.wifiOnly = v;
              changed();
            })),
            PdCell(title: pdTr('低电量时暂停'), subtitle: pdTr('电量低于 15% 且未充电时暂停'), trailing: Switch(value: s.pauseOnLowBattery, onChanged: (v) {
              s.pauseOnLowBattery = v;
              changed();
            })),
          ],
        ),
        PdGroup(
          footer: pdTr('小于 8MB 的文件走快速通道，不会排在大文件后面。'),
          children: [
            PdCell(
              title: pdTr('同时传输的文件数'),
              arrow: false,
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                PdIconButton(icon: LucideIcons.minus300, tooltip: pdTr('减少'), size: 18, onTap: s.concurrency > 1 ? () {
                  s.concurrency = s.concurrency - 1;
                  changed();
                } : null),
                SizedBox(width: 24, child: Text('${s.concurrency}', textAlign: TextAlign.center, style: TextStyle(fontSize: PdFont.item, color: c.text))),
                PdIconButton(icon: LucideIcons.plus300, tooltip: pdTr('增加'), size: 18, onTap: s.concurrency < 6 ? () {
                  s.concurrency = s.concurrency + 1;
                  changed();
                } : null),
              ]),
            ),
          ],
        ),
        PdGroup(
          footer: pdTr('关闭后，电脑发来的文件留在文件传输助手里，点一下再接收。'),
          children: [
            PdCell(title: pdTr('自动接收电脑发来的文件'), trailing: Switch(value: s.autoReceive, onChanged: (v) => s.autoReceive = v)),
          ],
        ),
        const _AssistantSyncSettings(),
        const _SaveLocations(),
      ]),
    );
  }
}

/**
 * _AssistantSyncSettings：文件传输助手与其他电脑互相同步的设置
 */
class _AssistantSyncSettings extends StatefulWidget {
  const _AssistantSyncSettings();

  @override
  State<_AssistantSyncSettings> createState() => _AssistantSyncSettingsState();
}

class _AssistantSyncSettingsState extends State<_AssistantSyncSettings> {
  ({bool receive, bool autoSmall})? _value;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = context.read<AppState>().scope?.conn.api;
    if (api == null) return;
    try {
      final v = await api.assistantSyncSettings();
      if (mounted) setState(() => _value = v);
    } on ApiException {
      // 电脑不在线时保持不可操作
    }
  }

  Future<void> _set({bool? receive, bool? autoSmall}) async {
    final api = context.read<AppState>().scope?.conn.api;
    final cur = _value;
    if (api == null || cur == null || _saving) return;
    final next = (
      receive: receive ?? cur.receive,
      autoSmall: autoSmall ?? cur.autoSmall,
    );
    setState(() => _saving = true);
    try {
      await api.setAssistantSyncSettings(
        receive: next.receive,
        autoSmall: next.autoSmall,
      );
      if (mounted) setState(() => _value = next);
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = _value;
    final receive = v?.receive ?? true;
    final disabled = v == null || _saving;
    return PdGroup(
      header: pdTr('其他设备的文件'),
      footer: pdTr('已配对电脑发来的文件会先出现在文件传输助手里，点过后才下载到这台电脑。'),
      children: [
        PdCell(
          title: pdTr('接收其他设备发来的文件'),
          subtitle: pdTr('关闭后不再出现其他电脑发来的文件'),
          trailing: Switch(
            value: receive,
            onChanged: disabled ? null : (x) => _set(receive: x),
          ),
        ),
        PdCell(
          title: pdTr('自动接收小于 10 MB 的文件'),
          subtitle: pdTr('大文件仍然需要点一下接收'),
          trailing: Switch(
            value: v?.autoSmall ?? false,
            onChanged: disabled || !receive
                ? null
                : (x) => _set(autoSmall: x),
          ),
        ),
      ],
    );
  }
}

/**
 * _SaveLocations：文件保存位置——电脑收件目录（可用文件夹选择器更换，立即生效）与手机工作空间
 */
class _SaveLocations extends StatefulWidget {
  const _SaveLocations();

  @override
  State<_SaveLocations> createState() => _SaveLocationsState();
}

class _SaveLocationsState extends State<_SaveLocations> {
  ({String inbox, String defaultWorkspace})? _dirs;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await context.read<AppState>().scope?.conn.api.dirs();
      if (mounted && d != null) setState(() => _dirs = d);
    } on ApiException {
      // 电脑不在线时只显示手机上的位置
    }
  }

  /** _change：用文件夹选择器更换电脑收件目录 */
  Future<void> _change() async {
    final p = await pickComputerFolder(context, title: pdTr('电脑收件目录'), action: pdTr('使用这个文件夹'));
    if (p == null || !mounted) return;
    try {
      await context.read<AppState>().scope!.conn.api.setDirs(inbox: p);
      if (mounted) toast(context, pdTr('已更换'));
      await _load();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _dirs;
    final phone = context.watch<AppState>().phone;
    return PdGroup(
      header: pdTr('文件保存位置'),
      footer: pdTr('两边互传的文件分别存到电脑收件目录和手机工作空间下的日期文件夹。'),
      children: [
        PdCell(icon: LucideIcons.monitorDown300, title: pdTr('电脑收件目录'), subtitle: d?.inbox ?? pdTr('电脑不在线'), onTap: d == null ? null : _change),
        PdCell(icon: LucideIcons.smartphone300, title: pdTr('手机工作空间'), subtitle: phone.root, onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PhoneSpacePage()))),
      ],
    );
  }
}

/**
 * PhoneSpacePage：手机工作空间——授权、查看与更换目录；电脑桌面端的「手机文件」管理的就是这个文件夹
 */
class PhoneSpacePage extends StatefulWidget {
  const PhoneSpacePage({super.key});

  @override
  State<PhoneSpacePage> createState() => _PhoneSpacePageState();
}

class _PhoneSpacePageState extends State<PhoneSpacePage> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(context.read<AppState>().phone.refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /** 从系统授权页回来时刷新授权状态 */
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(context.read<AppState>().phone.refresh());
  }

  /** _pick：用手机的文件夹选择器更换目录 */
  Future<void> _pick() async {
    final space = context.read<AppState>().phone;
    final p = await FilePicker.getDirectoryPath(dialogTitle: pdTr('选择手机工作空间'));
    if (p == null || !mounted) return;
    try {
      await space.setRoot(p);
      if (mounted) toast(context, pdTr('已更换'));
    } on PhoneFsError catch (e) {
      if (mounted) toast(context, e.message);
    } on FileSystemException {
      if (mounted) toast(context, pdTr('没有权限使用这个文件夹'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final space = context.watch<AppState>().phone;
    return ListenableBuilder(
      listenable: space,
      builder: (context, _) => Scaffold(
        appBar: PdBar(title: pdTr('手机工作空间')),
        body: ListView(padding: const EdgeInsets.only(top: 16), children: [
          PdGroup(
            footer: pdTr('电脑发来的文件存到这里的日期文件夹；电脑桌面端的「手机文件」可以浏览、上传、删除、新建文件夹和编辑这里的文件。'),
            children: [
              PdCell(icon: LucideIcons.folderOpen300, title: pdTr('目录'), subtitle: space.root, arrow: false),
              PdCell(
                icon: space.permitted ? LucideIcons.shieldCheck300 : LucideIcons.shieldAlert300,
                title: space.permitted ? pdTr('已授权访问手机存储') : pdTr('未授权访问手机存储'),
                subtitle: space.permitted ? '' : pdTr('授权后电脑才能管理这个文件夹'),
                trailing: space.permitted ? null : TextButton(onPressed: () => space.device.requestAllFiles(), child: Text(pdTr('去授权'))),
                arrow: false,
              ),
            ],
          ),
          PdGroup(children: [
            PdCell(icon: LucideIcons.folderCog300, title: pdTr('更换目录'), onTap: space.permitted ? _pick : null),
            if (space.root != space.defaultRoot)
              PdCell(icon: LucideIcons.rotateCcw300, title: pdTr('恢复默认目录'), subtitle: space.defaultRoot, onTap: () => space.setRoot(space.defaultRoot)),
          ]),
        ]),
      ),
    );
  }
}

/**
 * SecuritySettingsPage：安全设置
 */
class SecuritySettingsPage extends StatelessWidget {
  const SecuritySettingsPage({super.key});

  static const _graces = [(0, '每次都验证'), (1, '1 分钟'), (5, '5 分钟'), (15, '15 分钟')];

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSettings>();
    final gate = context.read<AuthGate>();
    final label = _graces.firstWhere((g) => g.$1 == s.graceMinutes, orElse: () => (s.graceMinutes, pdTr('ZX0XZ 分钟', [s.graceMinutes]))).$2;
    return Scaffold(
      appBar: PdBar(title: pdTr('安全设置')),
      body: ListView(padding: const EdgeInsets.only(top: 16), children: [
        PdGroup(
          footer: pdTr('打开 App、进入 Agent 会话或终端时需要指纹、面容或锁屏密码验证。'),
          children: [
            PdCell(
              title: pdTr('身份验证'),
              trailing: Switch(
                value: s.biometric,
                onChanged: (v) async {
                  // 关闭前先验证，防止他人关闭
                  if (!v) {
                    gate.lock();
                    if (!await gate.ensure(pdTr('验证身份以关闭身份验证'))) return;
                  }
                  s.biometric = v;
                },
              ),
            ),
            if (s.biometric)
              PdCell(
                title: pdTr('免验证时间'),
                value: pdTr(label),
                onTap: () async {
                  final i = await actionSheet(context, [for (final g in _graces) SheetAction(pdTr(g.$2), icon: g.$1 == s.graceMinutes ? LucideIcons.check300 : null)], title: pdTr('验证后多久内不再询问'));
                  if (i != null) s.graceMinutes = _graces[i].$1;
                },
              ),
          ],
        ),
        if (s.biometric)
          PdGroup(children: [
            PdCell(title: pdTr('立即锁定'), icon: LucideIcons.lock300, onTap: () {
              gate.lock();
              toast(context, pdTr('已锁定，下次进入会话或终端时需要验证'));
            }),
          ]),
      ]),
    );
  }
}

/**
 * ComputersPage：已配对的电脑
 */
class ComputersPage extends StatelessWidget {
  const ComputersPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final s = context.watch<AppSettings>();
    final c = context.pd;
    final current = app.host;
    final conn = app.scope?.conn;
    final status = conn?.status;
    final manual = conn?.manualAddress ?? '';
    return Scaffold(
      appBar: PdBar(title: pdTr('已配对的电脑')),
      body: ListView(padding: const EdgeInsets.only(top: 16), children: [
        if (app.hosts.isEmpty) SizedBox(height: 240, child: EmptyHint(icon: LucideIcons.laptop300, text: pdTr('还没有配对电脑'))),
        if (app.hosts.isNotEmpty)
          PdGroup(
            header: pdTr('点击切换电脑；点当前电脑重新连接'),
            children: [
              for (final h in app.hosts)
                PdCell(
                  icon: LucideIcons.laptop300,
                  title: h.name,
                  subtitle: h.id == current?.id
                      ? (conn?.online == true ? pdTr('在线 · ZX0XZ', [conn!.kindLabel]) : ((conn?.probing == true || conn?.link == LinkState.connecting) ? pdTr('连接中…') : pdTr('离线，点击重新连接')))
                      : pdTr('ZX0XZ 个连接地址', [h.addresses.length]),
                  arrow: false,
                  trailing: h.id == current?.id ? Icon(LucideIcons.check300, color: c.accent, size: 20) : null,
                  onTap: () async {
                    if (h.id != current?.id) {
                      await app.switchHost(h.id);
                      if (context.mounted) toast(context, pdTr('已切换到 ZX0XZ', [h.name]));
                      return;
                    }
                    toast(context, pdTr('正在连接…'));
                    final ok = await app.reconnect();
                    if (context.mounted) toast(context, ok ? pdTr('已连接') : (app.scope?.conn.lastError.isNotEmpty == true ? app.scope!.conn.lastError : pdTr('连接不上电脑')));
                  },
                ),
            ],
          ),
        if (current != null)
          PdGroup(
            header: pdTr('连接地址（默认自动选择，也可以点一个地址指定它）'),
            footer: pdTr('不在同一网络时：电脑和手机都安装并登录同一个 Tailscale 账号，连接后会自动记住电脑的 Tailscale 地址；也可以手动添加 Tailscale 名称或自建隧道的地址。'),
            children: [
              PdCell(
                icon: LucideIcons.route300,
                title: pdTr('自动选择'),
                subtitle: pdTr('局域网优先，延迟最低的地址'),
                arrow: false,
                trailing: manual.isEmpty ? Icon(LucideIcons.check300, color: c.accent, size: 20) : null,
                onTap: () async {
                  if (manual.isEmpty) return;
                  final ok = await app.useAddress('');
                  if (context.mounted) toast(context, ok ? pdTr('已改为自动选择') : pdTr('连接不上电脑'));
                },
              ),
              for (final a in conn?.host.addresses ?? current.addresses)
                PdCell(
                  title: a,
                  value: [
                    if (conn?.online == true && conn?.address == a) pdTr('正在使用'),
                    if (manual == a) pdTr('已指定'),
                    isTailscale(a) ? 'Tailscale' : pdTr('局域网'),
                  ].join(' · '),
                  arrow: false,
                  onTap: () async {
                    final i = await actionSheet(context, [SheetAction(pdTr('使用这个地址连接')), SheetAction(pdTr('删除这个地址'), danger: true)], title: a);
                    if (!context.mounted) return;
                    if (i == 0) {
                      toast(context, pdTr('正在连接…'));
                      final ok = await app.useAddress(a);
                      if (context.mounted) toast(context, ok ? pdTr('已连接到 ZX0XZ', [a]) : pdTr('连不上这个地址'));
                    } else if (i == 1) {
                      if (!await confirm(context, title: pdTr('删除这个地址'), message: a, ok: pdTr('删除'), danger: true) || !context.mounted) return;
                      if (!await app.removeAddress(a) && context.mounted) {
                        toast(context, pdTr('至少需要保留一个地址'));
                      }
                    }
                  },
                ),
              PdCell(
                icon: LucideIcons.plus300,
                title: pdTr('添加连接地址'),
                onTap: () async {
                  final v = await inputDialog(context, title: pdTr('添加连接地址'), hint: pdTr('例如 100.101.102.103 或 my-pc.tail1234.ts.net'));
                  if (v == null || v.trim().isEmpty) return;
                  final ok = await app.addAddress(v.trim());
                  if (context.mounted) toast(context, ok ? pdTr('已添加，正在尝试连接') : pdTr('这个地址已经存在'));
                },
              ),
            ],
          ),
        if (current != null)
          PdGroup(
            header: pdTr('当前电脑'),
            children: [
              PdCell(title: pdTr('证书指纹'), value: current.fingerprint.length > 16 ? '${current.fingerprint.substring(0, 16)}…' : current.fingerprint, arrow: false),
              if (status != null) PdCell(title: pdTr('电脑端版本'), value: status.version, arrow: false),
              if (status != null) PdCell(title: pdTr('系统'), value: status.os, arrow: false),
              PdCell(
                title: pdTr('解除配对'),
                danger: true,
                arrow: false,
                onTap: () async {
                  final ok = await confirm(context,
                      title: pdTr('解除与「ZX0XZ」的配对', [current.name]),
                      message: pdTr('将删除手机上与这台电脑相关的聊天缓存和传输记录。电脑上的会话和文件不受影响。'),
                      ok: pdTr('解除配对'),
                      danger: true);
                  if (ok) await app.removeHost(current.id);
                },
              ),
            ],
          ),
        PdGroup(
          footer: pdTr('关闭时直接连电脑并绕开代理；需要通过代理连接远程电脑时再打开。'),
          children: [
            PdCell(
              icon: LucideIcons.globe300,
              title: pdTr('允许走代理'),
              subtitle: pdTr('连接电脑与配对时使用代理'),
              trailing: Switch(
                value: s.allowProxy,
                onChanged: (v) => unawaited(app.setAllowProxy(v)),
              ),
            ),
          ],
        ),
        PdGroup(children: [
          PdCell(icon: LucideIcons.scanLine300, title: pdTr('配对新电脑'), onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PairPage()))),
        ]),
      ]),
    );
  }
}

/**
 * AboutPage：关于
 */
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Scaffold(
      appBar: PdBar(title: pdTr('关于')),
      body: ListView(children: [
        const SizedBox(height: 40),
        Center(
          child: ClipRRect(borderRadius: BorderRadius.circular(18), child: SvgPicture.asset('assets/icon/app-icon.svg', width: 72, height: 72, semanticsLabel: 'PocketDesk')),
        ),
        const SizedBox(height: 12),
        Center(child: Text('PocketDesk', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: c.text))),
        const SizedBox(height: 4),
        Center(child: Text(pdTr('版本 ZX0XZ', [appVersion]), style: TextStyle(fontSize: PdFont.summary, color: c.text3))),
        const SizedBox(height: 32),
        PdGroup(children: [
          PdCell(title: pdTr('开源许可'), onTap: () => showLicensePage(context: context, applicationName: 'PocketDesk', applicationVersion: appVersion)),
        ]),
        Padding(
          padding: const EdgeInsets.all(24),
          child: Text(pdTr('在手机上与电脑上的 AI 编程工具对话、浏览工作区文件、双向传输文件。\n所有数据只在你的手机与电脑之间传输。'),
              textAlign: TextAlign.center, style: TextStyle(fontSize: PdFont.time, color: c.text3, height: 1.6)),
        ),
      ]),
    );
  }
}

/**
 * RemotePage：异地连接——不在同一个局域网时通过 Tailscale（基于 WireGuard 的加密组网）连接电脑
 */
class RemotePage extends StatefulWidget {
  const RemotePage({super.key});

  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> with WidgetsBindingObserver {
  bool? _phoneReady;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /** 从浏览器或 Tailscale 回来时重新检测 */
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  /** _check：手机上是否已有 Tailscale 地址，并刷新电脑端状态 */
  Future<void> _check() async {
    final conn = context.read<AppState>().scope?.conn;
    var ready = false;
    try {
      for (final nic in await NetworkInterface.list()) {
        if (nic.addresses.any((a) => isTailscale(a.address))) ready = true;
      }
    } catch (_) {
      ready = false;
    }
    if (mounted) setState(() => _phoneReady = ready);
    if (conn != null) unawaited(conn.refreshStatus());
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final conn = app.scope?.conn;
    return ListenableBuilder(
      listenable: conn ?? ValueNotifier(0),
      builder: (context, _) {
        final st = conn?.status;
        final pc = switch (st?.remoteState) {
          'ready' => pdTr('已连通 · ZX0XZ', [st!.remoteAddresses.join('、')]),
          'offline' => pdTr('已安装，还没登录'),
          'missing' => pdTr('还没安装，在电脑端「设置 → 概览」里点「下载 Tailscale」'),
          _ => conn?.online == true ? pdTr('电脑端版本较旧，无法检测') : pdTr('电脑不在线'),
        };
        final phone = switch (_phoneReady) { true => pdTr('已连通'), false => pdTr('还没安装或没登录'), null => pdTr('检测中…') };
        return Scaffold(
          appBar: PdBar(title: pdTr('异地连接')),
          body: ListView(padding: const EdgeInsets.only(top: 16), children: [
            PdGroup(
              footer: pdTr('不在同一个局域网时，电脑和手机都装上 Tailscale 并登录同一个账号，就能在外面用流量连接电脑；手机会先试局域网，连不上自动改走 Tailscale。'),
              children: [
                PdCell(icon: LucideIcons.monitor300, title: pdTr('电脑'), subtitle: pc, arrow: false),
                PdCell(icon: LucideIcons.smartphone300, title: pdTr('本机'), subtitle: phone, arrow: false),
                if (conn?.online == true) PdCell(icon: LucideIcons.route300, title: pdTr('当前连接方式'), subtitle: conn!.kindLabel, arrow: false),
              ],
            ),
            PdGroup(children: [
              PdCell(icon: LucideIcons.download300, title: pdTr('下载 Tailscale'), subtitle: pdTr('打开 Tailscale 的下载页面'), onTap: () => app.phone.device.openTailscaleStore()),
              PdCell(icon: LucideIcons.refreshCw300, title: pdTr('重新检测'), onTap: _check),
            ]),
          ]),
        );
      },
    );
  }
}

