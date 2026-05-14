import 'dart:async';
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
  
  // Lista de comandos pré-definidos
  final List<String> _availableCommands = [
    '{"cmd": "START"}',
    '{"cmd": "STOP"}',
    '{"cmd": "RESET"}',
    '{"cmd": "CONFIG", "params": {"speed": 100, "mode": "auto"}}'
  ];
  String? _selectedCommand;

  final List<String> _statusLogs = [];
  final List<String> _deviceLogs = [];

  @override
  void initState() {
    super.initState();
    _protocol = BleChunkProtocol(_bleService);
    _selectedCommand = _availableCommands.first;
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

    // Parar de escanear após 5 segundos
    Future.delayed(const Duration(seconds: 5), () {
      if (mounted) {
        setState(() {
          _isScanning = false;
        });
      }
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
        // Negociar MTU alto (ex: 512)
        try {
          _mtu = await _bleService.requestMtu(_selectedDeviceId!, 512);
          print("MTU Negociado: $_mtu");
        } catch (e) {
          print("Erro ao negociar MTU: $e");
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
      });
    });

    _logsSub?.cancel();
    _logsSub = _protocol.listenToLogs(_selectedDeviceId!).listen((log) {
      setState(() {
        _deviceLogs.insert(0, log);
      });
    });
  }

  void _sendCommand() async {
    if (_selectedDeviceId == null || _connectionState != BleConnectionState.connected || _selectedCommand == null) return;
    
    await _protocol.sendCommand(_selectedDeviceId!, _selectedCommand!, _mtu);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Comando enviado!')),
    );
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
              flex: 2,
              child: ListView.builder(
                itemCount: _devices.length,
                itemBuilder: (context, index) {
                  final dev = _devices[index];
                  return RadioListTile<String>(
                    title: Text(dev.name),
                    subtitle: Text('${dev.id} | RSSI: ${dev.rssi}'),
                    value: dev.id,
                    groupValue: _selectedDeviceId,
                    onChanged: (val) {
                      setState(() {
                        _selectedDeviceId = val;
                      });
                    },
                  );
                },
              ),
            ),
          
          if (isConnected) ...[
            // COMMANDS
            Card(
              margin: const EdgeInsets.all(8.0),
              child: Padding(
                padding: const EdgeInsets.all(8.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('Comando F089', style: TextStyle(fontWeight: FontWeight.bold)),
                    DropdownButton<String>(
                      isExpanded: true,
                      value: _selectedCommand,
                      items: _availableCommands.map((cmd) {
                        return DropdownMenuItem(
                          value: cmd,
                          child: Text(cmd),
                        );
                      }).toList(),
                      onChanged: (val) {
                        setState(() {
                          _selectedCommand = val;
                        });
                      },
                    ),
                    ElevatedButton(
                      onPressed: _sendCommand,
                      child: const Text('Enviar Comando'),
                    ),
                  ],
                ),
              ),
            ),

            // STATUS F090
            Expanded(
              flex: 1,
              child: Card(
                margin: const EdgeInsets.all(8.0),
                child: Padding(
                  padding: const EdgeInsets.all(8.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('Status (F090)', style: TextStyle(fontWeight: FontWeight.bold)),
                      Expanded(
                        child: ListView.builder(
                          itemCount: _statusLogs.length,
                          itemBuilder: (c, i) => Text(_statusLogs[i], style: const TextStyle(fontSize: 12)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // LOGS F091
            Expanded(
              flex: 2,
              child: Card(
                margin: const EdgeInsets.all(8.0),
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
                      Expanded(
                        child: ListView.builder(
                          itemCount: _deviceLogs.length,
                          itemBuilder: (c, i) => Text(_deviceLogs[i], style: const TextStyle(fontSize: 12)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
