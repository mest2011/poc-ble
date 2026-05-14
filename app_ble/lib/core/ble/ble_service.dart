import 'dart:async';

class BleDevice {
  final String id;
  final String name;
  final int rssi;

  BleDevice({
    required this.id,
    required this.name,
    required this.rssi,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BleDevice &&
          runtimeType == other.runtimeType &&
          id == other.id;

  @override
  int get hashCode => id.hashCode;
}

enum BleConnectionState {
  connecting,
  connected,
  disconnecting,
  disconnected,
}

abstract class BleService {
  /// Solicita permissões e verifica status do Bluetooth
  Future<bool> checkAndRequestPermissions();

  /// Escaneia dispositivos
  Stream<BleDevice> scanForDevices();

  /// Conecta a um dispositivo e retorna um Stream de mudança de estado de conexão
  Stream<BleConnectionState> connectToDevice(String deviceId);

  /// Desconecta de um dispositivo
  Future<void> disconnect(String deviceId);

  /// Solicita negociação de MTU (apenas Android)
  Future<int> requestMtu(String deviceId, int mtu);

  /// Escreve dados em uma característica
  Future<void> writeCharacteristic(
    String deviceId, {
    required String serviceUuid,
    required String characteristicUuid,
    required List<int> data,
    bool withoutResponse = false,
  });

  /// Lê dados em uma característica
  Future<List<int>> readCharacteristic(
    String deviceId, {
    required String serviceUuid,
    required String characteristicUuid,
  });

  /// Inscreve em uma característica para notificações (Notify)
  Stream<List<int>> subscribeToCharacteristic(
    String deviceId, {
    required String serviceUuid,
    required String characteristicUuid,
  });
}
