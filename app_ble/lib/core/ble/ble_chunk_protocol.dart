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

  Stream<String> _listenToChunked(String deviceId, String charUuid) {
    int expectedMsgId = -1;
    int expectedTotalChunks = 0;
    int receivedChunks = 0;
    int totalPayloadSize = 0;
    List<int> assembledPayload = [];

    return bleService
        .subscribeToCharacteristic(
      deviceId,
      serviceUuid: serviceUuid,
      characteristicUuid: charUuid,
    )
        .transform(StreamTransformer.fromHandlers(
      handleData: (data, sink) {
        if (data.length < 9) return;

        var buffer = ByteData.sublistView(Uint8List.fromList(data));
        int msgId = buffer.getUint8(0);
        int chunkIdx = buffer.getUint16(1, Endian.little);
        int totalChunks = buffer.getUint16(3, Endian.little);
        int totalLen = buffer.getUint32(5, Endian.little); // Tamanho total esperado (com CRC)

        if (chunkIdx == 0) {
          expectedMsgId = msgId;
          expectedTotalChunks = totalChunks;
          totalPayloadSize = totalLen;
          receivedChunks = 0;
          assembledPayload.clear();
          print(">>> Início de Chunk (Char: $charUuid) MsgID: $msgId, Total: $totalChunks, Len: $totalLen");
        }

        if (msgId == expectedMsgId && chunkIdx == receivedChunks) {
          // Importante: Não pegar o 'data' inteiro se houver padding do sistema (zeros extras)
          // O chunk atual deve ter no máximo (totalLen - bytes_ja_recebidos)
          int remaining = totalPayloadSize - assembledPayload.length;
          int availableInPacket = data.length - 9;
          int toAdd = (availableInPacket > remaining) ? remaining : availableInPacket;
          
          assembledPayload.addAll(data.sublist(9, 9 + toAdd));
          receivedChunks++;
          print(">>> Chunk $receivedChunks/$expectedTotalChunks recebido. Payload parcial: ${assembledPayload.length}/$totalPayloadSize");

          if (receivedChunks == expectedTotalChunks) {
            if (assembledPayload.length >= 4) {
              var actualPayload = assembledPayload.sublist(0, assembledPayload.length - 4);
              var receivedCrcBytes = assembledPayload.sublist(assembledPayload.length - 4);
              int receivedCrc = (receivedCrcBytes[0] |
                  (receivedCrcBytes[1] << 8) |
                  (receivedCrcBytes[2] << 16) |
                  (receivedCrcBytes[3] << 24)) & 0xFFFFFFFF;

              int calculatedCrc = Crc32().convert(actualPayload).toBigInt().toInt() & 0xFFFFFFFF;

              if (receivedCrc == calculatedCrc) {
                // allowMalformed ajuda a não crashar se o ESP mandar algo bizarro, 
                // mas com o CRC OK, a string deve estar íntegra.
                sink.add(utf8.decode(actualPayload, allowMalformed: true));
                print(">>> Reassemblagem completa com SUCESSO (CRC OK)!");
              } else {
                print("ERRO CRC! Recebido: $receivedCrc, Calculado: $calculatedCrc");
                sink.add('Erro de CRC na remontagem! Recebido: $receivedCrc != $calculatedCrc');
              }
            } else {
               sink.add(utf8.decode(assembledPayload, allowMalformed: true));
            }
            expectedMsgId = -1;
          }
        } else {
          print(">>> ERRO Sequência Chunk: Esperado $receivedChunks, Recebido $chunkIdx");
          expectedMsgId = -1;
        }
      },
    ));
  }

  /// Escuta logs grandes remontando os chunks
  Stream<String> listenToLogs(String deviceId) {
    return _listenToChunked(deviceId, logsCharUuid);
  }

  /// Escuta status simples que agora também vem por chunk devido ao tamanho
  Stream<String> listenToStatus(String deviceId) {
    return _listenToChunked(deviceId, statusCharUuid);
  }

  /// Pede os logs enviando o comando na F089, o ESP vai responder notificando na F091
  Future<void> requestLogs(String deviceId, int mtu) async {
    await sendCommand(deviceId, '{"cmd":"GET_LOGS"}', mtu);
  }
}
