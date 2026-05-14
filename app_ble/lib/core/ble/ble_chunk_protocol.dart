import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:crclib/catalog.dart';
import 'ble_service.dart';

class BleChunkProtocol {
  final BleService bleService;

  // UUIDs
  static const String serviceUuid = "12345678-1234-5678-1234-56789abcdef0";
  static const String cmdCharUuid = "0000f089-0000-1000-8000-00805f9b34fb";
  static const String statusCharUuid = "0000f090-0000-1000-8000-00805f9b34fb";
  static const String logsCharUuid = "0000f091-0000-1000-8000-00805f9b34fb";

  BleChunkProtocol(this.bleService);

  /// Envia um comando fragmentado para o dispositivo
  Future<void> sendCommand(String deviceId, String command, int mtu) async {
    List<int> payloadBytes = utf8.encode(command);
    int totalLen = payloadBytes.length;
    
    // Calcula CRC
    final crcValue = Crc32().convert(payloadBytes).toBigInt().toInt();
    
    // Adiciona o CRC (4 bytes) no final
    List<int> payloadWithCrc = List.from(payloadBytes);
    payloadWithCrc.add(crcValue & 0xFF);
    payloadWithCrc.add((crcValue >> 8) & 0xFF);
    payloadWithCrc.add((crcValue >> 16) & 0xFF);
    payloadWithCrc.add((crcValue >> 24) & 0xFF);

    int totalLenWithCrc = payloadWithCrc.length;
    int maxPayloadPerChunk = mtu > 12 ? (mtu - 12) : 20;
    int totalChunks = (totalLenWithCrc + maxPayloadPerChunk - 1) ~/ maxPayloadPerChunk;

    int msgId = DateTime.now().millisecondsSinceEpoch % 256;
    int dataSent = 0;

    for (int i = 0; i < totalChunks; i++) {
      int chunkPayloadSize = maxPayloadPerChunk;
      if (dataSent + chunkPayloadSize > totalLenWithCrc) {
        chunkPayloadSize = totalLenWithCrc - dataSent;
      }

      var buffer = ByteData(9 + chunkPayloadSize);
      buffer.setUint8(0, msgId);
      buffer.setUint16(1, i, Endian.little);
      buffer.setUint16(3, totalChunks, Endian.little);
      buffer.setUint32(5, totalLenWithCrc, Endian.little);

      for (int j = 0; j < chunkPayloadSize; j++) {
        buffer.setUint8(9 + j, payloadWithCrc[dataSent + j]);
      }

      await bleService.writeCharacteristic(
        deviceId,
        serviceUuid: serviceUuid,
        characteristicUuid: cmdCharUuid,
        data: buffer.buffer.asUint8List().toList(),
        withoutResponse: true,
      );

      dataSent += chunkPayloadSize;
      await Future.delayed(const Duration(milliseconds: 20)); // Prevenir buffer overflow no envio
    }
  }

  /// Escuta logs grandes remontando os chunks
  Stream<String> listenToLogs(String deviceId) {
    int expectedMsgId = -1;
    int expectedTotalChunks = 0;
    int receivedChunks = 0;
    List<int> assembledPayload = [];

    return bleService
        .subscribeToCharacteristic(
      deviceId,
      serviceUuid: serviceUuid,
      characteristicUuid: logsCharUuid,
    )
        .transform(StreamTransformer.fromHandlers(
      handleData: (data, sink) {
        if (data.length < 9) return;

        var buffer = ByteData.sublistView(Uint8List.fromList(data));
        int msgId = buffer.getUint8(0);
        int chunkIdx = buffer.getUint16(1, Endian.little);
        int totalChunks = buffer.getUint16(3, Endian.little);
        // int totalLen = buffer.getUint32(5, Endian.little);

        if (chunkIdx == 0) {
          expectedMsgId = msgId;
          expectedTotalChunks = totalChunks;
          receivedChunks = 0;
          assembledPayload.clear();
        }

        if (msgId == expectedMsgId && chunkIdx == receivedChunks) {
          assembledPayload.addAll(data.sublist(9));
          receivedChunks++;

          if (receivedChunks == expectedTotalChunks) {
            // Remontou tudo. Separar payload e CRC
            if (assembledPayload.length > 4) {
              var actualPayload = assembledPayload.sublist(0, assembledPayload.length - 4);
              var receivedCrcBytes = assembledPayload.sublist(assembledPayload.length - 4);
              int receivedCrc = (receivedCrcBytes[0] |
                  (receivedCrcBytes[1] << 8) |
                  (receivedCrcBytes[2] << 16) |
                  (receivedCrcBytes[3] << 24)) & 0xFFFFFFFF;

              int calculatedCrc = Crc32().convert(actualPayload).toBigInt().toInt() & 0xFFFFFFFF;

              if (receivedCrc == calculatedCrc) {
                sink.add(utf8.decode(actualPayload));
              } else {
                print("ERRO CRC! Recebido: $receivedCrc, Calculado: $calculatedCrc");
                sink.add('Erro de CRC na remontagem! Recebido: $receivedCrc != $calculatedCrc');
              }
            }
            expectedMsgId = -1;
          }
        } else {
          // Erro na sequência
          expectedMsgId = -1;
        }
      },
    ));
  }

  /// Escuta status simples
  Stream<String> listenToStatus(String deviceId) {
    return bleService
        .subscribeToCharacteristic(
      deviceId,
      serviceUuid: serviceUuid,
      characteristicUuid: statusCharUuid,
    )
        .map((data) => utf8.decode(data));
  }

  /// Pede os logs enviando apenas a flag de notificação e forçando leitura, ou um comando específico.
  /// No nosso firmware, ao ler a característica, ele vai enviar via notify.
  Future<void> requestLogs(String deviceId) async {
    await bleService.readCharacteristic(
      deviceId,
      serviceUuid: serviceUuid,
      characteristicUuid: logsCharUuid,
    );
  }
}
