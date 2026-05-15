#include <Arduino.h>
#include <WiFi.h>
#include <ArduinoJson.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>
#include <BLEScan.h>

// Definir UUIDs
#define SERVICE_UUID        "12345678-1234-5678-1234-56789abcdef0"
#define CHAR_CMD_UUID       "0000F089-0000-1000-8000-00805F9B34FB"
#define CHAR_STATUS_UUID    "0000F090-0000-1000-8000-00805F9B34FB"
#define CHAR_LOGS_UUID      "0000F091-0000-1000-8000-00805F9B34FB"

#define RGB_LED_PIN 21

void setLedStatus(uint8_t r, uint8_t g, uint8_t b) {
#if defined(RGB_BUILTIN) || defined(ARDUINO_ESP32S3_DEV) || true
    neopixelWrite(RGB_LED_PIN, r, g, b);
#endif
}

BLEServer* pServer = NULL;
BLECharacteristic* pCmdChar = NULL;
BLECharacteristic* pStatusChar = NULL;
BLECharacteristic* pLogsChar = NULL;

bool deviceConnected = false;
uint16_t current_mtu = 23;
unsigned long lastLedActivity = 0;

String logs_json = "[]";
String wifi_networks_json = "[]";
bool is_scanning_wifi = false;

// Variáveis BLE Scan
String ble_devices_json = "[]";
bool is_scanning_ble = false;
BLEScan* pBLEScan = NULL;
std::vector<String> foundBleDevices;

class MyAdvertisedDeviceCallbacks : public BLEAdvertisedDeviceCallbacks {
    void onResult(BLEAdvertisedDevice advertisedDevice) {
        String name = advertisedDevice.getName().c_str();
        if (name.length() > 0) {
            String entry = name + " (" + String(advertisedDevice.getAddress().toString().c_str()) + ")";
            bool exists = false;
            for (String dev : foundBleDevices) {
                if (dev == entry) { exists = true; break; }
            }
            if (!exists) foundBleDevices.push_back(entry);
        }
    }
};

void scanBleCompleteCB(BLEScanResults foundDevices) {
    StaticJsonDocument<2048> doc;
    JsonArray array = doc.to<JsonArray>();
    int count = 0;
    for (String dev : foundBleDevices) {
        if (count++ < 10) array.add(dev); // Limitar a 10 dispositivos para economizar RAM
    }
    String output;
    serializeJson(doc, output);
    ble_devices_json = output;
    
    is_scanning_ble = false;
    foundBleDevices.clear();
    Serial.println("Scan BLE concluído.");
}

void scanBLENetworks() {
    if (is_scanning_ble || pBLEScan == NULL) return;
    is_scanning_ble = true;
    foundBleDevices.clear();
    Serial.println("Iniciando scan de BLE...");
    pBLEScan->start(5, scanBleCompleteCB, false); 
}

// Variáveis de Blink
int blink_count = 0;
int blink_current = 0;
bool blink_state = false;
uint8_t blink_r = 0, blink_g = 0, blink_b = 0;
unsigned long lastBlinkTime = 0;

void startBlink(uint8_t r, uint8_t g, uint8_t b, int count) {
    blink_r = r; blink_g = g; blink_b = b;
    blink_count = count * 2; 
    blink_current = 0; blink_state = true;
    lastBlinkTime = millis();
    setLedStatus(r, g, b);
}

// Variáveis de Controle de LED
bool is_processing = false;
unsigned long processingTimeout = 0;
unsigned long connectedTime = 0;

void updateLed() {
    if (blink_count > 0) return; // Blink tem prioridade
    
    if (millis() < processingTimeout) {
        setLedStatus(64, 64, 64); // Branco (Processando)
    } else if (deviceConnected) {
        if (millis() - connectedTime < 3000) {
            setLedStatus(0, 64, 0); // Verde (Conectado recentemente)
        } else {
            setLedStatus(64, 0, 64); // Roxo (Idle conectado)
        }
    } else {
        setLedStatus(64, 0, 64); // Roxo (Idle aguardando conexão)
    }
}

// Variáveis RX
uint8_t rx_expected_msg_id = 0;
uint16_t rx_expected_chunks = 0;
uint16_t rx_received_chunks = 0;
uint32_t rx_total_len = 0;
String rx_payload = "";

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

class MyServerCallbacks : public BLEServerCallbacks {
    void onConnect(BLEServer* pServer) {
        deviceConnected = true;
        connectedTime = millis();
        updateLed();
        current_mtu = pServer->getPeerMTU(pServer->getConnId());
    }
    void onDisconnect(BLEServer* pServer) {
        deviceConnected = false;
        updateLed();
        pServer->startAdvertising();
    }
};

void logCommand(String cmd) {
    if (logs_json.length() > 512) logs_json = "[]"; 
    if (logs_json.length() > 2) {
        logs_json.remove(logs_json.length() - 1);
        logs_json += ",";
    } else {
        logs_json.remove(logs_json.length() - 1);
    }
    cmd.replace("\"", "'");
    logs_json += "{\"t\":" + String(millis()) + ",\"c\":\"" + cmd + "\"}]";
}

void scanWiFiNetworks() {
    is_scanning_wifi = true;
    WiFi.scanNetworks(true); 
}

void sendChunkedData(BLECharacteristic* pChar, String dataStr, uint8_t msg_id) {
    if (!deviceConnected) return;
    static const int mtu_max_safe_buffer = 600;
    
    current_mtu = pServer->getPeerMTU(pServer->getConnId());

    size_t total_len = dataStr.length();
    const uint8_t* data = (const uint8_t*)dataStr.c_str();
    
    uint32_t crc = calculateCRC32(data, total_len);
    size_t max_payload_per_chunk = (current_mtu > 12) ? (current_mtu - 12) : 10; 
    size_t data_with_crc_len = total_len + 4;
    uint16_t total_chunks = (data_with_crc_len + max_payload_per_chunk - 1) / max_payload_per_chunk;

    Serial.printf("MTU: %d | Enviando %d bytes em %d chunks (Char: %s)\n", (int)current_mtu, (int)data_with_crc_len, (int)total_chunks, pChar->getUUID().toString().c_str());

    uint8_t chunk_buffer[mtu_max_safe_buffer]; 
    size_t data_sent = 0;
    for (uint16_t i = 0; i < total_chunks; i++) {
        size_t chunk_payload_size = max_payload_per_chunk;
        if (data_sent + chunk_payload_size > data_with_crc_len) chunk_payload_size = data_with_crc_len - data_sent;

        chunk_buffer[0] = msg_id;
        chunk_buffer[1] = i & 0xFF; chunk_buffer[2] = (i >> 8) & 0xFF;
        chunk_buffer[3] = total_chunks & 0xFF; chunk_buffer[4] = (total_chunks >> 8) & 0xFF;
        chunk_buffer[5] = data_with_crc_len & 0xFF; chunk_buffer[6] = (data_with_crc_len >> 8) & 0xFF;
        chunk_buffer[7] = (data_with_crc_len >> 16) & 0xFF; chunk_buffer[8] = (data_with_crc_len >> 24) & 0xFF;

        for (size_t j = 0; j < chunk_payload_size; j++) {
            size_t g_idx = data_sent + j;
            if (g_idx < total_len) chunk_buffer[9 + j] = data[g_idx];
            else chunk_buffer[9 + j] = (crc >> ((g_idx - total_len) * 8)) & 0xFF;
        }
        pChar->setValue(chunk_buffer, 9 + chunk_payload_size);
        pChar->notify();
        data_sent += chunk_payload_size;
        delay(15); 
    }
}

class CmdCallbacks : public BLECharacteristicCallbacks {
    void onWrite(BLECharacteristic *pCharacteristic) {
        String value = pCharacteristic->getValue();
        if (value.length() < 9) return;
        const uint8_t* data = (const uint8_t*)value.c_str();
        uint8_t msg_id = data[0];
        uint16_t chunk_idx = data[1] | (data[2] << 8);
        uint16_t total_chunks = data[3] | (data[4] << 8);
        if (chunk_idx == 0) {
            rx_expected_msg_id = msg_id; rx_expected_chunks = total_chunks;
            rx_received_chunks = 0; rx_payload = "";
        }
        if (msg_id == rx_expected_msg_id && chunk_idx == rx_received_chunks) {
            for (size_t i = 0; i < value.length() - 9; i++) rx_payload += (char)data[9 + i];
            rx_received_chunks++;
            if (rx_received_chunks == total_chunks) {
                if (rx_payload.length() >= 4) {
                    rx_payload.remove(rx_payload.length() - 4);
                }
                
                Serial.printf("Comando Recebido: %s\n", rx_payload.c_str());
                logCommand(rx_payload);
                
                processingTimeout = millis() + 500; // Piscar branco por 500ms
                updateLed();

                StaticJsonDocument<1024> cmdDoc;
                if (!deserializeJson(cmdDoc, rx_payload)) {
                    String cmdType = cmdDoc["cmd"] | "";
                    if (cmdType == "WIFI_SCAN") scanWiFiNetworks();
                    else if (cmdType == "BLE_SCAN") scanBLENetworks();
                    else if (cmdType == "GET_LOGS") sendChunkedData(pLogsChar, logs_json, 99);
                    else if (cmdType == "WIFI_CONFIG") WiFi.begin(cmdDoc["ssid"] | "", cmdDoc["pass"] | "");
                    else if (cmdType == "BLINK") startBlink((cmdDoc["color"] == "RED" ? 64 : 0), (cmdDoc["color"] == "GREEN" ? 64 : 0), (cmdDoc["color"] == "BLUE" ? 64 : 0), cmdDoc["count"] | 1);
                }
            }
        }
    }
};

bool initial_scans_done = false;

void setup() {
    Serial.begin(115200);
    delay(1000); 
    setLedStatus(64, 0, 64); // Roxo no boot
    
    WiFi.mode(WIFI_STA);
    WiFi.disconnect();
    
    BLEDevice::init("ESP32S3");
    pServer = BLEDevice::createServer();
    pServer->setCallbacks(new MyServerCallbacks());

    BLEService *pService = pServer->createService(SERVICE_UUID);
    pCmdChar = pService->createCharacteristic(CHAR_CMD_UUID, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
    pCmdChar->setCallbacks(new CmdCallbacks());
    
    pStatusChar = pService->createCharacteristic(CHAR_STATUS_UUID, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
    pStatusChar->addDescriptor(new BLE2902());
    
    pLogsChar = pService->createCharacteristic(CHAR_LOGS_UUID, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
    pLogsChar->addDescriptor(new BLE2902());

    pService->start();
    BLEAdvertising *pAdvertising = BLEDevice::getAdvertising();
    pAdvertising->addServiceUUID(SERVICE_UUID);
    pAdvertising->setScanResponse(true);
    BLEDevice::startAdvertising();

    pBLEScan = BLEDevice::getScan();
    pBLEScan->setAdvertisedDeviceCallbacks(new MyAdvertisedDeviceCallbacks());
    pBLEScan->setActiveScan(true);

    updateLed();
    Serial.println("Sistema Pronto. Aguardando conexão...");
}

void loop() {
    if (!initial_scans_done) {
        initial_scans_done = true;
        scanWiFiNetworks();
        scanBLENetworks();
    }

    if (blink_count > 0) {
        if (millis() - lastBlinkTime > 300) {
            blink_state = !blink_state;
            if (blink_state) setLedStatus(blink_r, blink_g, blink_b);
            else setLedStatus(0, 0, 0);
            blink_current++; lastBlinkTime = millis();
            if (blink_current >= blink_count) {
                blink_count = 0; 
                updateLed(); // Retorna ao estado normal
            }
        }
    } else {
        updateLed(); // Mantém o LED atualizado
    }

    if (is_scanning_wifi) {
        int n = WiFi.scanComplete();
        if (n >= 0) {
            StaticJsonDocument<1024> doc; JsonArray array = doc.to<JsonArray>();
            for (int i = 0; i < (n > 10 ? 10 : n); ++i) array.add(WiFi.SSID(i));
            String output;
            serializeJson(doc, output);
            wifi_networks_json = output;
            WiFi.scanDelete(); is_scanning_wifi = false;
        } else if (n == WIFI_SCAN_FAILED) is_scanning_wifi = false;
    }

    static unsigned long lastStatusTime = 0;
    if (deviceConnected && millis() - lastStatusTime > 1000) { 
        lastStatusTime = millis();
        
        StaticJsonDocument<2048> doc;
        doc["status"] = "online";
        doc["uptime"] = millis();
        doc["mtu"] = current_mtu;
        doc["wifi"] = (WiFi.status() == WL_CONNECTED);
        
        if (wifi_networks_json != "[]") {
            StaticJsonDocument<1024> netDoc; deserializeJson(netDoc, wifi_networks_json);
            doc["nets"] = netDoc.as<JsonArray>();
        } else {
            doc.createNestedArray("nets");
        }

        if (ble_devices_json != "[]") {
            StaticJsonDocument<1024> bleDoc; deserializeJson(bleDoc, ble_devices_json);
            doc["bles"] = bleDoc.as<JsonArray>();
        } else {
            doc.createNestedArray("bles");
        }
        
        String statusJson; 
        serializeJson(doc, statusJson);
        sendChunkedData(pStatusChar, statusJson, 88);
    }
    delay(20);
}

