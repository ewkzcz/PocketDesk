/**
 * 设备状态：网络类型（Wi-Fi / 移动网络 / 无网络）与电量、省电模式，合并为传输队列使用的 NetState。
 */
library;

import 'dart:async';

import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

import '../net/lan_bypass.dart';
import 'transfer_manager.dart';

/** DeviceSignals：设备状态来源，测试时替换 */
abstract class DeviceSignals {
  /** current：当前状态 */
  Future<NetState> current();

  /** changes：状态变化（网络变化时 networkChanged 为 true） */
  Stream<({NetState state, bool networkChanged})> changes();
}

/** netStateFrom：由网络类型与电量计算状态（电量低于 15% 且未充电视为低电量） */
NetState netStateFrom(List<ConnectivityResult> r, int level, BatteryState battery, bool saver, {bool physicalWifi = false}) {
  final wifi = r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet) || (r.contains(ConnectivityResult.vpn) && physicalWifi);
  final online = r.any((x) => x != ConnectivityResult.none);
  final charging = battery == BatteryState.charging || battery == BatteryState.full;
  return NetState(wifi: wifi, online: online, lowBattery: !charging && level >= 0 && level < 15, powerSave: saver);
}

/**
 * SystemSignals：系统实现，电量每分钟刷新一次
 */
class SystemSignals implements DeviceSignals {
  final _conn = Connectivity();
  final _battery = Battery();
  List<ConnectivityResult> _net = const [ConnectivityResult.wifi];
  LanNetworkStatus _lan = (vpn: false, wifi: false);
  int _level = 100;
  BatteryState _state = BatteryState.unknown;
  bool _saver = false;

  /** _read：读取电量信息，平台不支持时保持默认 */
  Future<void> _read() async {
    try {
      _level = await _battery.batteryLevel;
      _state = await _battery.batteryState;
      _saver = await _battery.isInBatterySaveMode;
    } catch (_) {
      // 忽略
    }
  }

  /** _readLan：同步底层 VPN 与物理 Wi-Fi/以太网接口状态 */
  Future<bool> _readLan() async {
    final next = await LanBypass.status();
    final changed = next.vpn != _lan.vpn || next.wifi != _lan.wifi;
    _lan = next;
    return changed;
  }

  @override
  Future<NetState> current() async {
    try {
      _net = await _conn.checkConnectivity();
    } catch (_) {
      // 忽略
    }
    await _readLan();
    await _read();
    return netStateFrom(_net, _level, _state, _saver, physicalWifi: _lan.wifi);
  }

  @override
  Stream<({NetState state, bool networkChanged})> changes() {
    late StreamController<({NetState state, bool networkChanged})> out;
    final subs = <StreamSubscription<dynamic>>[];
    Timer? tick;
    Timer? netTick;
    void emit(bool net) => out.add((state: netStateFrom(_net, _level, _state, _saver, physicalWifi: _lan.wifi), networkChanged: net));
    out = StreamController(
      onListen: () {
        subs.add(_conn.onConnectivityChanged.listen((r) async {
          _net = r;
          await _readLan();
          emit(true);
        }, onError: (_) {}));
        subs.add(_battery.onBatteryStateChanged.listen((s) async {
          await _read();
          emit(false);
        }, onError: (_) {}));
        tick = Timer.periodic(const Duration(minutes: 1), (_) async {
          await _read();
          emit(false);
        });
        // 系统偶尔漏发网络切换或梯子开关事件，定时核对一次，切换 Wi-Fi、流量或梯子后能自动恢复
        netTick = Timer.periodic(const Duration(seconds: 15), (_) async {
          try {
            final r = await _conn.checkConnectivity();
            final netChanged = _sameNet(_net, r) == false;
            final lanChanged = await _readLan();
            _net = r;
            if (netChanged || lanChanged) emit(true);
          } catch (_) {
            // 忽略
          }
        });
      },
      onCancel: () {
        tick?.cancel();
        netTick?.cancel();
        for (final s in subs) {
          s.cancel();
        }
      },
    );
    return out.stream;
  }

  /** _sameNet：两次网络类型是否一致 */
  static bool _sameNet(List<ConnectivityResult> a, List<ConnectivityResult> b) {
    if (a.length != b.length) return false;
    for (final x in a) {
      if (!b.contains(x)) return false;
    }
    return true;
  }
}
