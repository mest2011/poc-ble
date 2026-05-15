import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import '../core/ble/ble_service.dart';
import '../core/ble/flutter_reactive_ble_service.dart';
import '../core/ble/ble_chunk_protocol.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final BleService _bleService = FlutterReactiveBleService();
  late BleChunkProtocol _protocol;

  bool _isScanning = false;
  List<BleDevice> _devices = [];
  String? _selectedDeviceId;

  BleConnectionState _connectionState = BleConnectionState.disconnected;
  StreamSubscription? _connectionSub;
  StreamSubscription? _statusSub;
  StreamSubscription? _logsSub;

  int _mtu = 23;
  String _uptime = "0s";
  bool _wifiStatus = false;
  
  List<String> _wifiNetworks = [];
  String? _selectedNetwork;
  final TextEditingController _passController = TextEditingController();
  List<String> _bleDevices = [];

  final List<String> _statusLogs = [];
  final List<String> _deviceLogs = [];

  // Tema de Cores Neon / Dark
  final Color _bgDark = const Color(0xFF0F0F13);
  final Color _cardDark = const Color(0xFF1C1C22);
  final Color _neonPurple = const Color(0xFFB026FF);
  final Color _neonBlue = const Color(0xFF00E5FF);
  final Color _textMuted = const Color(0xFF8E8E93);

  @override
  void initState() {
    super.initState();
    _protocol = BleChunkProtocol(_bleService);
    _checkPermissions();
  }

  Future<void> _checkPermissions() async {
    bool granted = await _bleService.checkAndRequestPermissions();
    if (!granted && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Permissões negadas ou Bluetooth desligado.', style: TextStyle(color: Colors.white)), backgroundColor: Colors.redAccent),
      );
    }
  }

  void _startScan() {
    setState(() {
      _isScanning = true;
      _devices.clear();
      _selectedDeviceId = null;
    });

    _bleService.scanForDevices().listen((device) {
      if (!_devices.any((d) => d.id == device.id)) {
        setState(() => _devices.add(device));
      }
    });

    Future.delayed(const Duration(seconds: 5), () {
      if (mounted) setState(() => _isScanning = false);
    });
  }

  void _connect() {
    if (_selectedDeviceId == null) return;

    _connectionSub?.cancel();
    _connectionSub = _bleService.connectToDevice(_selectedDeviceId!).listen((state) async {
      setState(() => _connectionState = state);

      if (state == BleConnectionState.connected) {
        try {
          _mtu = await _bleService.requestMtu(_selectedDeviceId!, 512);
        } catch (e) {
          _mtu = 23;
        }
        _subscribeToData();
      } else if (state == BleConnectionState.disconnected) {
        _statusSub?.cancel();
        _logsSub?.cancel();
      }
    });
  }

  void _disconnect() {
    if (_selectedDeviceId != null) {
      _bleService.disconnect(_selectedDeviceId!);
      _connectionSub?.cancel();
      _statusSub?.cancel();
      _logsSub?.cancel();
      setState(() => _connectionState = BleConnectionState.disconnected);
    }
  }

  void _subscribeToData() {
    if (_selectedDeviceId == null) return;

    _statusSub?.cancel();
    _statusSub = _protocol.listenToStatus(_selectedDeviceId!).listen((status) {
      setState(() {
        _statusLogs.insert(0, "[STATUS] $status");
        if (_statusLogs.length > 50) _statusLogs.removeLast();

        try {
          var json = jsonDecode(status);
          
          if (json['uptime'] != null) _uptime = "${(json['uptime'] / 1000).toStringAsFixed(1)}s";
          if (json['mtu'] != null) _mtu = json['mtu'];
          if (json['wifi'] != null) _wifiStatus = json['wifi'];

          if (json['nets'] != null) {
            List<String> nets = List<String>.from(json['nets']);
            if (nets.isNotEmpty && nets.join(',') != _wifiNetworks.join(',')) {
              _wifiNetworks = nets;
              if (!_wifiNetworks.contains(_selectedNetwork)) _selectedNetwork = null;
            }
          }
          if (json['bles'] != null) {
            List<String> bles = List<String>.from(json['bles']);
            if (bles.isNotEmpty && bles.join(',') != _bleDevices.join(',')) {
              _bleDevices = bles;
            }
          }
        } catch (e) {
          print("JSON Error: $e");
        }
      });
    });

    _logsSub?.cancel();
    _logsSub = _protocol.listenToLogs(_selectedDeviceId!).listen((log) {
      setState(() {
        _deviceLogs.insert(0, "[LOG] $log");
        if (_deviceLogs.length > 100) _deviceLogs.removeLast();
      });
    });
  }

  void _sendCmdString(String cmd) async {
    if (_selectedDeviceId == null || _connectionState != BleConnectionState.connected) return;
    await _protocol.sendCommand(_selectedDeviceId!, cmd, _mtu);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Comando enviado: $cmd', style: const TextStyle(color: Colors.white, fontSize: 12)),
      backgroundColor: _neonPurple,
      duration: const Duration(seconds: 1),
    ));
  }

  void _requestLogs() async {
    if (_selectedDeviceId == null || _connectionState != BleConnectionState.connected) return;
    await _protocol.requestLogs(_selectedDeviceId!, _mtu);
  }

  @override
  void dispose() {
    _connectionSub?.cancel();
    _statusSub?.cancel();
    _logsSub?.cancel();
    _passController.dispose();
    super.dispose();
  }

  Widget _buildStatusHeader() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cardDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _neonPurple.withOpacity(0.3), width: 1),
        boxShadow: [
          BoxShadow(color: _neonPurple.withOpacity(0.1), blurRadius: 10, spreadRadius: 2),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text("STATUS", style: TextStyle(color: Colors.grey, fontSize: 10, letterSpacing: 1.2)),
              const SizedBox(height: 4),
              Row(
                children: [
                  Icon(Icons.circle, color: _connectionState == BleConnectionState.connected ? Colors.greenAccent : Colors.redAccent, size: 12),
                  const SizedBox(width: 8),
                  Text(_connectionState.name.toUpperCase(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                ],
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text("MTU / UPTIME", style: TextStyle(color: Colors.grey, fontSize: 10, letterSpacing: 1.2)),
              const SizedBox(height: 4),
              Text("$_mtu / $_uptime", style: TextStyle(color: _neonBlue, fontWeight: FontWeight.bold)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTerminal(String title, List<String> lines, VoidCallback? onAction, String actionLabel) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey[850]!),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: _cardDark,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    const Icon(Icons.terminal, color: Colors.greenAccent, size: 16),
                    const SizedBox(width: 8),
                    Text(title, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
                  ],
                ),
                if (onAction != null)
                  InkWell(
                    onTap: onAction,
                    child: Text(actionLabel, style: TextStyle(color: _neonBlue, fontSize: 12, fontWeight: FontWeight.bold)),
                  )
              ],
            ),
          ),
          Container(
            height: 120,
            padding: const EdgeInsets.all(8),
            child: ListView.builder(
              itemCount: lines.length,
              itemBuilder: (c, i) => Text(
                lines[i],
                style: const TextStyle(color: Colors.greenAccent, fontFamily: 'monospace', fontSize: 11),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    bool isConnected = _connectionState == BleConnectionState.connected;

    return Theme(
      data: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: _bgDark,
        colorScheme: ColorScheme.dark(primary: _neonPurple, secondary: _neonBlue, surface: _cardDark),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: _neonPurple,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          ),
        ),
      ),
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: _bgDark,
          elevation: 0,
          title: const Text('ESP32 Dashboard', style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 1.0)),
          actions: [
            if (isConnected)
              IconButton(icon: const Icon(Icons.power_settings_new, color: Colors.redAccent), onPressed: _disconnect),
          ],
        ),
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!isConnected) ...[
                const SizedBox(height: 20),
                Center(
                  child: ElevatedButton.icon(
                    onPressed: _isScanning ? null : _startScan,
                    icon: _isScanning 
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : const Icon(Icons.bluetooth_searching),
                    label: Text(_isScanning ? 'BUSCANDO...' : 'PROCURAR DISPOSITIVOS'),
                    style: ElevatedButton.styleFrom(minimumSize: const Size(double.infinity, 50)),
                  ),
                ),
                const SizedBox(height: 20),
                Expanded(
                  child: ListView.separated(
                    itemCount: _devices.length,
                    separatorBuilder: (_, __) => Divider(color: Colors.grey[850]),
                    itemBuilder: (context, index) {
                      final dev = _devices[index];
                      bool isSelected = _selectedDeviceId == dev.id;
                      return ListTile(
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        tileColor: isSelected ? _neonPurple.withOpacity(0.1) : Colors.transparent,
                        leading: const CircleAvatar(backgroundColor: Colors.white10, child: Icon(Icons.memory, color: Colors.white)),
                        title: Text(dev.name.isEmpty ? "Desconhecido" : dev.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text(dev.id, style: TextStyle(color: _textMuted, fontSize: 11)),
                        trailing: Text('${dev.rssi} dBm', style: TextStyle(color: _neonBlue, fontSize: 12)),
                        onTap: () => setState(() => _selectedDeviceId = dev.id),
                      );
                    },
                  ),
                ),
                if (_selectedDeviceId != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 24.0, top: 8.0),
                    child: ElevatedButton(
                      onPressed: _connect,
                      style: ElevatedButton.styleFrom(backgroundColor: _neonBlue),
                      child: const Text('CONECTAR AO DISPOSITIVO', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
                    ),
                  ),
              ] else ...[
                const SizedBox(height: 10),
                _buildStatusHeader(),
                const SizedBox(height: 16),
                
                Expanded(
                  child: ListView(
                    physics: const BouncingScrollPhysics(),
                    children: [
                      // CONTROLE LED
                      Text("CONTROLES DE HARDWARE", style: TextStyle(color: _textMuted, fontSize: 10, letterSpacing: 1.2)),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: _cardDark, borderRadius: BorderRadius.circular(16)),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            _buildLedBtn("RED", Colors.redAccent, "3x"),
                            _buildLedBtn("GREEN", Colors.greenAccent, "2x"),
                            _buildLedBtn("BLUE", Colors.blueAccent, "1x"),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),

                      // REDES E BLE
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text("WIFI CONFIG", style: TextStyle(color: _textMuted, fontSize: 10, letterSpacing: 1.2)),
                                    InkWell(onTap: () => _sendCmdString('{"cmd":"WIFI_SCAN"}'), child: Icon(Icons.refresh, size: 16, color: _neonBlue))
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(color: _cardDark, borderRadius: BorderRadius.circular(16)),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12),
                                        decoration: BoxDecoration(color: _bgDark, borderRadius: BorderRadius.circular(8)),
                                        child: DropdownButtonHideUnderline(
                                          child: DropdownButton<String>(
                                            isExpanded: true,
                                            hint: const Text('SSID', style: TextStyle(fontSize: 12)),
                                            value: _selectedNetwork,
                                            dropdownColor: _cardDark,
                                            items: _wifiNetworks.map((net) => DropdownMenuItem(value: net, child: Text(net, style: const TextStyle(fontSize: 12)))).toList(),
                                            onChanged: (val) => setState(() => _selectedNetwork = val),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      SizedBox(
                                        height: 40,
                                        child: TextField(
                                          controller: _passController,
                                          obscureText: true,
                                          style: const TextStyle(fontSize: 12),
                                          decoration: InputDecoration(
                                            hintText: 'Senha',
                                            filled: true,
                                            fillColor: _bgDark,
                                            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      ElevatedButton(
                                        onPressed: () {
                                          if (_selectedNetwork != null) _sendCmdString('{"cmd":"WIFI_CONFIG","ssid":"$_selectedNetwork","pass":"${_passController.text}"}');
                                        },
                                        style: ElevatedButton.styleFrom(backgroundColor: _neonBlue, padding: const EdgeInsets.symmetric(vertical: 0)),
                                        child: const Text('SALVAR', style: TextStyle(color: Colors.black, fontSize: 12, fontWeight: FontWeight.bold)),
                                      )
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text("BLE DEVICES", style: TextStyle(color: _textMuted, fontSize: 10, letterSpacing: 1.2)),
                                    InkWell(onTap: () => _sendCmdString('{"cmd":"BLE_SCAN"}'), child: Icon(Icons.refresh, size: 16, color: _neonBlue))
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Container(
                                  height: 144,
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(color: _cardDark, borderRadius: BorderRadius.circular(16)),
                                  child: _bleDevices.isEmpty
                                    ? const Center(child: Text("Nenhum device", style: TextStyle(color: Colors.grey, fontSize: 11)))
                                    : ListView.builder(
                                        itemCount: _bleDevices.length,
                                        itemBuilder: (c, i) => Padding(
                                          padding: const EdgeInsets.only(bottom: 6.0),
                                          child: Text(_bleDevices[i], style: const TextStyle(fontSize: 10, color: Colors.white70)),
                                        ),
                                      ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),

                      // TERMINAIS
                      _buildTerminal("Live Status (F090)", _statusLogs, null, ""),
                      const SizedBox(height: 12),
                      _buildTerminal("System Logs (F091)", _deviceLogs, _requestLogs, "ATUALIZAR"),
                      const SizedBox(height: 20),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLedBtn(String colorName, Color color, String label) {
    int count = colorName == "RED" ? 3 : (colorName == "GREEN" ? 2 : 1);
    return InkWell(
      onTap: () => _sendCmdString('{"cmd":"BLINK","color":"$colorName","count":$count}'),
      borderRadius: BorderRadius.circular(50),
      child: Container(
        width: 60, height: 60,
        decoration: BoxDecoration(
          color: _bgDark,
          shape: BoxShape.circle,
          border: Border.all(color: color.withOpacity(0.5), width: 2),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.lightbulb, color: color, size: 20),
            Text(label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white)),
          ],
        ),
      ),
    );
  }
}

