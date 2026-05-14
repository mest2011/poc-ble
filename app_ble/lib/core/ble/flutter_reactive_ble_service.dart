import 'dart:async';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:permission_handler/permission_handler.dart';
import 'ble_service.dart';

class FlutterReactiveBleService implements BleService {
  final FlutterReactiveBle _ble = FlutterReactiveBle();
  StreamSubscription<ConnectionStateUpdate>? _connectionSubscription;

  @override
  Future<bool> checkAndRequestPermissions() async {
    Map<Permission, PermissionStatus> statuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.location,
    ].request();

    bool allGranted = statuses.values.every((status) => status.isGranted);
    
    if (allGranted) {
      // Check if bluetooth is on
      return _ble.statusStream.first.then((status) => status == BleStatus.ready);
    }
    return false;
  }

  @override
  Stream<BleDevice> scanForDevices() {
    return _ble.scanForDevices(withServices: []).map((device) {
      return BleDevice(
        id: device.id,
        name: device.name.isEmpty ? 'Unknown Device' : device.name,
        rssi: device.rssi,
      );
    });
  }

  @override
  Stream<BleConnectionState> connectToDevice(String deviceId) {
    // Para simplificar, convertemos o stream nativo para o nosso state
    return _ble.connectToDevice(
      id: deviceId,
      connectionTimeout: const Duration(seconds: 10),
    ).map((update) {
      switch (update.connectionState) {
        case DeviceConnectionState.connecting:
          return BleConnectionState.connecting;
        case DeviceConnectionState.connected:
          return BleConnectionState.connected;
        case DeviceConnectionState.disconnecting:
          return BleConnectionState.disconnecting;
        case DeviceConnectionState.disconnected:
          return BleConnectionState.disconnected;
      }
    });
  }

  @override
  Future<void> disconnect(String deviceId) async {
    // No flutter_reactive_ble a desconexão ocorre cancelando a subscription da conexão.
    // Como a biblioteca expõe connectToDevice via Stream, o cancelamento seria feito quem chamou.
    // Para um helper simples, assumimos que quem assinou o Stream vai cancelá-lo.
    // Vamos adicionar um método auxiliar no App principal se precisarmos forçar.
  }

  @override
  Future<int> requestMtu(String deviceId, int mtu) async {
    return await _ble.requestMtu(deviceId: deviceId, mtu: mtu);
  }

  @override
  Future<void> writeCharacteristic(
    String deviceId, {
    required String serviceUuid,
    required String characteristicUuid,
    required List<int> data,
    bool withoutResponse = false,
  }) async {
    final characteristic = QualifiedCharacteristic(
      serviceId: Uuid.parse(serviceUuid),
      characteristicId: Uuid.parse(characteristicUuid),
      deviceId: deviceId,
    );

    if (withoutResponse) {
      await _ble.writeCharacteristicWithoutResponse(characteristic, value: data);
    } else {
      await _ble.writeCharacteristicWithResponse(characteristic, value: data);
    }
  }

  @override
  Future<List<int>> readCharacteristic(
    String deviceId, {
    required String serviceUuid,
    required String characteristicUuid,
  }) async {
    final characteristic = QualifiedCharacteristic(
      serviceId: Uuid.parse(serviceUuid),
      characteristicId: Uuid.parse(characteristicUuid),
      deviceId: deviceId,
    );
    return await _ble.readCharacteristic(characteristic);
  }

  @override
  Stream<List<int>> subscribeToCharacteristic(
    String deviceId, {
    required String serviceUuid,
    required String characteristicUuid,
  }) {
    final characteristic = QualifiedCharacteristic(
      serviceId: Uuid.parse(serviceUuid),
      characteristicId: Uuid.parse(characteristicUuid),
      deviceId: deviceId,
    );
    return _ble.subscribeToCharacteristic(characteristic);
  }
}
