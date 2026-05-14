#include <Arduino.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>

// Definir UUIDs
#define SERVICE_UUID        "12345678-1234-5678-1234-56789abcdef0"
#define CHAR_CMD_UUID       "0000F089-0000-1000-8000-00805F9B34FB"
#define CHAR_STATUS_UUID    "0000F090-0000-1000-8000-00805F9B34FB"
#define CHAR_LOGS_UUID      "0000F091-0000-1000-8000-00805F9B34FB"

#define RGB_LED_PIN 48

void setLedStatus(uint8_t r, uint8_t g, uint8_t b) {
#if defined(RGB_BUILTIN) || defined(ARDUINO_ESP32S3_DEV) || true
    // Utiliza a função nativa do core do ESP32 para controlar o LED WS2812
    neopixelWrite(RGB_LED_PIN, r, g, b);
#endif
}
BLEServer* pServer = NULL;
BLECharacteristic* pCmdChar = NULL;
BLECharacteristic* pStatusChar = NULL;
BLECharacteristic* pLogsChar = NULL;

bool deviceConnected = false;
uint16_t current_mtu = 23; // MTU Padrão inicial
unsigned long lastLedActivity = 0;

String logs_json = "[]";

// Variáveis para remontagem do RX (Comandos recebidos)
uint8_t rx_expected_msg_id = 0;
uint16_t rx_expected_chunks = 0;
uint16_t rx_received_chunks = 0;
uint32_t rx_total_len = 0;
String rx_payload = "";

// Função simples de CRC32 para validar o payload
uint32_t calculateCRC32(const uint8_t *data, size_t length) {
    uint32_t crc = 0xFFFFFFFF;
    for (size_t i = 0; i < length; i++) {
        crc ^= data[i];
        for (uint8_t j = 0; j < 8; j++) {
            if (crc & 1) crc = (crc >> 1) ^ 0xEDB88320;
            else crc >>= 1;
        }
    }
    return ~crc;
}

// Callback do Servidor para gerenciar conexão e MTU
class MyServerCallbacks : public BLEServerCallbacks {
    void onConnect(BLEServer* pServer) {
        deviceConnected = true;
        setLedStatus(0, 64, 0); // Verde (Conectado)
        // Ao conectar, tentamos pegar o MTU da conexão
        current_mtu = pServer->getPeerMTU(pServer->getConnId());
        Serial.printf("Dispositivo conectado. MTU Inicial: %d\n", current_mtu);
    }

    void onDisconnect(BLEServer* pServer) {
        deviceConnected = false;
        setLedStatus(0, 0, 64); // Azul (Desconectado / Aguardando)
        Serial.println("Dispositivo desconectado.");
        pServer->startAdvertising(); // Reiniciar advertising
    }
    
    // O evento onMtuChanged pode não estar diretamente exposto nos callbacks padrão do BLEServer dependendo da versão do core.
    // Usaremos a propriedade current_mtu que pode ser atualizada dinamicamente.
};

void logCommand(String cmd) {
    if (logs_json.length() > 2) {
        logs_json.remove(logs_json.length() - 1); // remove ']'
        logs_json += ",";
    } else {
        logs_json.remove(logs_json.length() - 1); // remove ']'
    }
    
    // Escapar aspas duplas no comando
    cmd.replace("\"", "\\\"");
    
    logs_json += "{\"time\":" + String(millis()) + ",\"cmd\":\"" + cmd + "\"}]";
    Serial.println("Log atualizado.");
}

// Callback para recebimento de comandos (F089)
class CmdCallbacks : public BLECharacteristicCallbacks {
    void onWrite(BLECharacteristic *pCharacteristic) {
        String value = pCharacteristic->getValue();
        size_t len = value.length();
        
        lastLedActivity = millis();
        setLedStatus(64, 0, 64); // Roxo (Recebendo dados)

        if (len < 9) {
            Serial.println("Erro: Chunk muito pequeno para conter o cabeçalho.");
            return;
        }

        const uint8_t* data = (const uint8_t*)value.c_str();
        
        uint8_t msg_id = data[0];
        uint16_t chunk_idx = data[1] | (data[2] << 8);
        uint16_t total_chunks = data[3] | (data[4] << 8);
        uint32_t total_len = data[5] | (data[6] << 8) | (data[7] << 16) | (data[8] << 24);
        
        size_t payload_len = len - 9;
        
        Serial.printf("RX Chunk %d/%d (MsgID: %d)\n", chunk_idx + 1, total_chunks, msg_id);

        if (chunk_idx == 0) {
            rx_expected_msg_id = msg_id;
            rx_expected_chunks = total_chunks;
            rx_received_chunks = 0;
            rx_total_len = total_len;
            rx_payload = "";
        }

        if (msg_id == rx_expected_msg_id && chunk_idx == rx_received_chunks) {
            // Adiciona o payload deste chunk
            for (size_t i = 0; i < payload_len; i++) {
                rx_payload += (char)data[9 + i];
            }
            rx_received_chunks++;

            if (rx_received_chunks == total_chunks) {
                Serial.println("Mensagem completa recebida remontada!");
                
                // Se a mensagem for maior que 4 bytes, os ultimos 4 bytes podem ser o CRC enviado pelo App para validação
                // Por simplicidade neste exemplo, trataremos todo o payload recebido como string do comando
                // O aplicativo pode opcionalmente anexar o CRC no final da string do payload para dupla checagem.
                
                // Processa a mensagem completa
                Serial.printf("Comando Recebido: %s\n", rx_payload.c_str());
                logCommand(rx_payload);
                
                // Limpar para a proxima
                rx_payload = "";
            }
        } else {
            Serial.println("Erro: Ordem de chunk incorreta ou ID da mensagem diferente.");
            rx_payload = ""; // Reset no estado de recepção
        }
    }
};

// Função para enviar dados grandes usando chunks e CRC para qualquer característica (ex: F091 Logs)
void sendChunkedData(BLECharacteristic* pChar, String dataStr, uint8_t msg_id) {
    if (!deviceConnected) return;

    size_t total_len = dataStr.length();
    const uint8_t* data = (const uint8_t*)dataStr.c_str();
    
    lastLedActivity = millis();
    setLedStatus(64, 0, 64); // Roxo (Enviando dados)
    
    // Calcula CRC de toda a payload
    uint32_t crc = calculateCRC32(data, total_len);
    Serial.printf("Enviando dados... Tamanho Total: %d, CRC32: %08X, MTU Atual: %d\n", total_len, crc, current_mtu);
    
    // Tamanho max do chunk será MTU - 3 (GATT overhead) - 9 (Cabeçalho do nosso protocolo) = MTU - 12
    // Para garantir compatibilidade caso o app não negocie MTU de cara, definimos um limite seguro:
    size_t max_payload_per_chunk = current_mtu > 12 ? (current_mtu - 12) : 20; 
    
    // Vamos anexar o CRC32 de 4 bytes ao final do dado a ser enviado
    size_t data_with_crc_len = total_len + 4;
    
    uint16_t total_chunks = (data_with_crc_len + max_payload_per_chunk - 1) / max_payload_per_chunk;

    uint8_t buffer[512]; // Buffer temp para enviar chunk

    size_t data_sent = 0;
    
    for (uint16_t i = 0; i < total_chunks; i++) {
        size_t chunk_payload_size = max_payload_per_chunk;
        if (data_sent + chunk_payload_size > data_with_crc_len) {
            chunk_payload_size = data_with_crc_len - data_sent;
        }

        buffer[0] = msg_id;
        buffer[1] = i & 0xFF; buffer[2] = (i >> 8) & 0xFF;
        buffer[3] = total_chunks & 0xFF; buffer[4] = (total_chunks >> 8) & 0xFF;
        buffer[5] = data_with_crc_len & 0xFF; buffer[6] = (data_with_crc_len >> 8) & 0xFF;
        buffer[7] = (data_with_crc_len >> 16) & 0xFF; buffer[8] = (data_with_crc_len >> 24) & 0xFF;

        for (size_t j = 0; j < chunk_payload_size; j++) {
            size_t global_idx = data_sent + j;
            if (global_idx < total_len) {
                buffer[9 + j] = data[global_idx];
            } else {
                // Últimos 4 bytes são o CRC
                uint8_t crc_idx = global_idx - total_len;
                buffer[9 + j] = (crc >> (crc_idx * 8)) & 0xFF;
            }
        }

        pChar->setValue(buffer, 9 + chunk_payload_size);
        pChar->notify();
        
        data_sent += chunk_payload_size;
        
        Serial.printf("Enviado Chunk %d/%d (Tamanho Payload: %d)\n", i + 1, total_chunks, chunk_payload_size);
        delay(20); // Pequeno delay para nao afogar a pilha BLE do ESP
    }
    Serial.println("Envio concluído.");
}

// Callback para leitura de logs
class LogsCallbacks : public BLECharacteristicCallbacks {
    void onRead(BLECharacteristic *pCharacteristic) {
        // Se a aplicação tentar um READ simples, enviamos os chunks via NOTIFY
        Serial.println("Requisição de leitura de LOGs recebida. Iniciando envio via chunks...");
        // Usamos um msg_id aleatório ou sequencial. Aqui usamos 99 para exemplificar.
        sendChunkedData(pLogsChar, logs_json, 99);
        
        // Respondemos o READ simples com um aviso
        pCharacteristic->setValue("Use Notifications");
    }
};

void setup() {
    Serial.begin(115200);
    setLedStatus(64, 64, 0); // Amarelo (Inicializando BLE)
    Serial.println("Inicializando Servidor BLE GATT...");

    // Inicializa o BLE
    BLEDevice::init("ESP32-S3_BLE_Server");
    // Caso queira forçar um MTU maior de cara:
    BLEDevice::setMTU(512);

    pServer = BLEDevice::createServer();
    pServer->setCallbacks(new MyServerCallbacks());

    BLEService *pService = pServer->createService(SERVICE_UUID);

    // Característica F089 (Comandos) - Write
    pCmdChar = pService->createCharacteristic(
        CHAR_CMD_UUID,
        BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR
    );
    pCmdChar->setCallbacks(new CmdCallbacks());

    // Característica F090 (Status) - Read / Notify
    pStatusChar = pService->createCharacteristic(
        CHAR_STATUS_UUID,
        BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY
    );
    pStatusChar->addDescriptor(new BLE2902());

    // Característica F091 (Logs) - Read / Notify
    pLogsChar = pService->createCharacteristic(
        CHAR_LOGS_UUID,
        BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY
    );
    pLogsChar->addDescriptor(new BLE2902());
    pLogsChar->setCallbacks(new LogsCallbacks());

    pService->start();

    // Start advertising
    BLEAdvertising *pAdvertising = BLEDevice::getAdvertising();
    pAdvertising->addServiceUUID(SERVICE_UUID);
    pAdvertising->setScanResponse(true);
    pAdvertising->setMinPreferred(0x06);  
    pAdvertising->setMinPreferred(0x12);
    BLEDevice::startAdvertising();
    setLedStatus(0, 0, 64); // Azul (Aguardando conexão)
    Serial.println("Aguardando conexão de clientes...");
}

void loop() {
    // Retorna o LED para Verde se já passou o tempo de rx/tx
    if (deviceConnected && lastLedActivity > 0 && millis() - lastLedActivity > 100) {
        setLedStatus(0, 64, 0);
        lastLedActivity = 0;
    }

    // Opcional: Atualizar status F090 periodicamente se conectado
    if (deviceConnected) {
        String statusJson = "{\"status\":\"online\",\"uptime\":" + String(millis()) + "}";
        pStatusChar->setValue(statusJson.c_str());
        pStatusChar->notify();
    }
    
    delay(10); // Reduzido o delay do loop para o LED voltar a cor rapidamente
}
