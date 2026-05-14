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
  
  // Lista de redes e configs
  List<String> _wifiNetworks = [];
  String? _selectedNetwork;
  final TextEditingController _passController = TextEditingController();

  final List<String> _statusLogs = [];
  final List<String> _deviceLogs = [];

  @override
  void initState() {
    super.initState();
    _protocol = BleChunkProtocol(_bleService);
    _checkPermissions();
  }

  Future<void> _checkPermissions() async {
    bool granted = await _bleService.checkAndRequestPermissions();
    if (!granted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Permissões de Bluetooth negadas ou Bluetooth desligado.')),
        );
      }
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
        setState(() {
          _devices.add(device);
        });
      }
    }).onError((e) {
      print("Scan Error: $e");
    });

    Future.delayed(const Duration(seconds: 5), () {
      if (mounted) setState(() => _isScanning = false);
    });
  }

  void _connect() {
    if (_selectedDeviceId == null) return;

    _connectionSub?.cancel();
    _connectionSub = _bleService.connectToDevice(_selectedDeviceId!).listen((state) async {
      setState(() {
        _connectionState = state;
      });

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
      setState(() {
        _connectionState = BleConnectionState.disconnected;
      });
    }
  }

  void _subscribeToData() {
    if (_selectedDeviceId == null) return;

    _statusSub?.cancel();
    _statusSub = _protocol.listenToStatus(_selectedDeviceId!).listen((status) {
      setState(() {
        _statusLogs.insert(0, status);
        if (_statusLogs.length > 20) _statusLogs.removeLast();

        try {
          var json = jsonDecode(status);
          if (json['networks'] != null) {
            List<String> nets = List<String>.from(json['networks']);
            if (nets.isNotEmpty && nets.join(',') != _wifiNetworks.join(',')) {
              _wifiNetworks = nets;
              if (!_wifiNetworks.contains(_selectedNetwork)) {
                _selectedNetwork = null;
              }
            }
          }
        } catch (e) {
          // Ignore invalid JSON in status log
        }
      });
    });

    _logsSub?.cancel();
    _logsSub = _protocol.listenToLogs(_selectedDeviceId!).listen((log) {
      setState(() {
        _deviceLogs.insert(0, log);
      });
    });
  }

  void _sendCmdString(String cmd) async {
    if (_selectedDeviceId == null || _connectionState != BleConnectionState.connected) return;
    await _protocol.sendCommand(_selectedDeviceId!, cmd, _mtu);
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Comando enviado!')));
  }

  void _requestLogs() async {
    if (_selectedDeviceId == null || _connectionState != BleConnectionState.connected) return;
    await _protocol.requestLogs(_selectedDeviceId!);
  }

  @override
  void dispose() {
    _connectionSub?.cancel();
    _statusSub?.cancel();
    _logsSub?.cancel();
    _passController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    bool isConnected = _connectionState == BleConnectionState.connected;

    return Scaffold(
      appBar: AppBar(title: const Text('BLE Control ESP32')),
      body: Column(
        children: [
          // SCAN & DEVICES
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: Row(
              children: [
                ElevatedButton(
                  onPressed: _isScanning || isConnected ? null : _startScan,
                  child: Text(_isScanning ? 'Buscando...' : 'Buscar Dispositivos'),
                ),
                const SizedBox(width: 10),
                if (!isConnected)
                  ElevatedButton(
                    onPressed: _selectedDeviceId == null ? null : _connect,
                    child: const Text('Conectar'),
                  ),
                if (isConnected)
                  ElevatedButton(
                    onPressed: _disconnect,
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
                    child: const Text('Desconectar'),
                  ),
              ],
            ),
          ),
          if (!isConnected && _devices.isNotEmpty)
            Expanded(
              flex: 1,
              child: ListView.builder(
                itemCount: _devices.length,
                itemBuilder: (context, index) {
                  final dev = _devices[index];
                  return RadioListTile<String>(
                    title: Text(dev.name),
                    subtitle: Text('${dev.id} | RSSI: ${dev.rssi}'),
                    value: dev.id,
                    groupValue: _selectedDeviceId,
                    onChanged: (val) => setState(() => _selectedDeviceId = val),
                  );
                },
              ),
            ),
          
          if (isConnected) ...[
            Expanded(
              flex: 3,
              child: ListView(
                padding: const EdgeInsets.all(8.0),
                children: [
                  // CONTROLES DE LED
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text('Controles do LED RGB', style: TextStyle(fontWeight: FontWeight.bold)),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              ElevatedButton(
                                onPressed: () => _sendCmdString('{"cmd":"BLINK","color":"RED","count":3}'),
                                style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                                child: const Text('🔴 3x', style: TextStyle(color: Colors.white)),
                              ),
                              ElevatedButton(
                                onPressed: () => _sendCmdString('{"cmd":"BLINK","color":"GREEN","count":2}'),
                                style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
                                child: const Text('🟢 2x', style: TextStyle(color: Colors.white)),
                              ),
                              ElevatedButton(
                                onPressed: () => _sendCmdString('{"cmd":"BLINK","color":"BLUE","count":1}'),
                                style: ElevatedButton.styleFrom(backgroundColor: Colors.blue),
                                child: const Text('🔵 1x', style: TextStyle(color: Colors.white)),
                              ),
                            ],
                          )
                        ],
                      ),
                    ),
                  ),

                  // CONTROLES DE WIFI
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Configuração WiFi', style: TextStyle(fontWeight: FontWeight.bold)),
                              ElevatedButton(
                                onPressed: () => _sendCmdString('{"cmd":"WIFI_SCAN"}'),
                                child: const Text('Forçar Scan'),
                              )
                            ],
                          ),
                          DropdownButton<String>(
                            isExpanded: true,
                            hint: const Text('Selecione uma rede'),
                            value: _selectedNetwork,
                            items: _wifiNetworks.map((net) => DropdownMenuItem(value: net, child: Text(net))).toList(),
                            onChanged: (val) => setState(() => _selectedNetwork = val),
                          ),
                          TextField(
                            controller: _passController,
                            decoration: const InputDecoration(labelText: 'Senha da Rede'),
                            obscureText: true,
                          ),
                          const SizedBox(height: 8),
                          ElevatedButton(
                            onPressed: () {
                              if (_selectedNetwork != null) {
                                _sendCmdString('{"cmd":"WIFI_CONFIG","ssid":"$_selectedNetwork","pass":"${_passController.text}"}');
                              } else {
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Selecione uma rede primeiro.')));
                              }
                            },
                            child: const Text('Conectar ao WiFi'),
                          )
                        ],
                      ),
                    ),
                  ),

                  // STATUS F090
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text('Status (F090)', style: TextStyle(fontWeight: FontWeight.bold)),
                          SizedBox(
                            height: 100,
                            child: ListView.builder(
                              itemCount: _statusLogs.length,
                              itemBuilder: (c, i) => Text(_statusLogs[i], style: const TextStyle(fontSize: 12)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // LOGS F091
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Logs Dispositivo (F091)', style: TextStyle(fontWeight: FontWeight.bold)),
                              TextButton(
                                onPressed: _requestLogs,
                                child: const Text('Ler Logs (Notify)'),
                              )
                            ],
                          ),
                          SizedBox(
                            height: 150,
                            child: ListView.builder(
                              itemCount: _deviceLogs.length,
                              itemBuilder: (c, i) => Text(_deviceLogs[i], style: const TextStyle(fontSize: 12)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
