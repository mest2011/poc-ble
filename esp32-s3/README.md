# Servidor BLE GATT para ESP32-S3

Este firmware implementa um servidor BLE no ESP32-S3 focado no recebimento de comandos e no envio de relatórios e logs de status longos, superando as limitações padrão do pacote BLE (MTU) através de um protocolo customizado de Chunks com verificação dinâmica de CRC32.

## Características do Servidor

- **Service UUID**: `12345678-1234-5678-1234-56789abcdef0`
- **F089 (Comandos)**: `0000F089-0000-1000-8000-00805F9B34FB`
  - **Propriedades**: `WRITE`, `WRITE_NO_RESPONSE`
  - **Uso**: Recebe comandos fragmentados enviados pelo aplicativo.
- **F090 (Status)**: `0000F090-0000-1000-8000-00805F9B34FB`
  - **Propriedades**: `READ`, `NOTIFY`
  - **Uso**: Relata o status simples do dispositivo (JSON pequeno que cabe em um pacote único), ex: `{"status":"online", "uptime":1234}`.
- **F091 (Logs)**: `0000F091-0000-1000-8000-00805F9B34FB`
  - **Propriedades**: `READ`, `NOTIFY`
  - **Uso**: Envia o histórico completo de logs JSON. Caso o log seja extenso, a transmissão ocorrerá de forma fragmentada (Chunks) através de Notifications disparadas após um pedido de leitura, respeitando o tamanho do MTU.

## Protocolo de Chunks e CRC Dinâmico

O Bluetooth Low Energy possui um limite máximo por pacote (MTU). Por padrão, é de 23 bytes (podendo chegar até 517 bytes no ESP32). Para transmitir logs grandes e comandos JSON com segurança, utilizamos um cabeçalho anexado ao início de cada pacote fragmentado (Chunk) e um CRC32 embutido no final da mensagem completa para validação de integridade.

### MTU Dinâmico e Tamanho do Chunk
O cálculo do pacote é totalmente adaptativo. O servidor BLE lê o MTU da conexão (via `getPeerMTU` no pareamento/conexão).
- **Tamanho Útil do Chunk**: `MTU Negociado - 3 (Overhead GATT) - 9 (Overhead do Cabeçalho) = Tamanho do Payload por Chunk`.
- Caso o aplicativo não tenha capacidade de negociar o MTU e mantenha os 23 bytes iniciais, o payload fica limitado de forma segura, evitando buffer overflow.

### Estrutura do Pacote (Header: 9 Bytes)

Cada pacote enviado/recebido deve respeitar o formato binário a seguir:

| Byte Inicial | Tamanho | Descrição |
| :--- | :--- | :--- |
| `0` | 1 byte | `msg_id`: ID único da mensagem (0-255). Usado para não misturar pacotes de transações diferentes. |
| `1` | 2 bytes | `chunk_index`: Índice do pedaço atual (0 até `total_chunks - 1`), em Little-Endian. |
| `3` | 2 bytes | `total_chunks`: Quantidade total de pedaços da mensagem, em Little-Endian. |
| `5` | 4 bytes | `total_length`: Tamanho final da mensagem (Payload completo + 4 bytes do CRC32 final), em Little-Endian. |
| `9` | `N` bytes | `Payload`: O conteúdo da mensagem em si. |

### Validação de Integridade (CRC32)

Ao enviar os logs via **F091**, o dispositivo ESP32 vai calcular o **CRC32** de todo o conteúdo string do log.
- Estes **4 bytes** gerados pelo CRC32 são anexados no exato final da mensagem enviada (como se fossem os últimos 4 bytes do Payload no último chunk).
- Quando o aplicativo mobile juntar todos os payloads recebidos, ele deverá validar os mesmos com unsigned 32-bits antes de processar os dados.

### Formatos de Comandos (F089)
O sistema aceita entradas JSON pela Característica de Comando F089. Sendo divididas pelo protocolo Chunk se excederem o MTU:
- **LED Blink**: `{"cmd":"BLINK", "color":"RED", "count":3}` (Cores: RED, GREEN, BLUE).
- **Scan de Redes WiFi**: `{"cmd":"WIFI_SCAN"}`
- **Conectar ao WiFi**: `{"cmd":"WIFI_CONFIG", "ssid":"SuaRede", "pass":"SenhaAqui"}`
- **Scan Dispositivos BLE**: `{"cmd":"BLE_SCAN"}`
- **Requisitar Logs**: `{"cmd":"GET_LOGS"}`

### Payload de Status (F090)
A F090 é uma notificação periódica (a cada 0.5 segundos) enviada através do protocolo de Chunks que reflete o estado da conexão, MTU e devices:
```json
{
  "status": "online",
  "uptime": 12345,
  "mtu": 512,
  "wifi_connected": false,
  "networks": ["Rede 1", "Rede 2"],
  "ble_devices": ["DeviceA (00:11:22:33:44:55)"]
}
```

## Feedback Visual (LED RGB - Pino 48)

O firmware utiliza o LED RGB embutido na placa (comum em placas como o ESP32-S3-DevKit) para fornecer um feedback visual de estado, facilitando os testes sem precisar olhar a tela do celular:

- 🟡 **Amarelo**: Placa inicializando o Bluetooth.
- 🔵 **Azul**: Aguardando pareamento/conexão (Advertising).
- 🟢 **Verde**: Dispositivo conectado ao aplicativo.
- 🟣 **Roxo (Pisca rápido)**: Dispositivo está enviando ou recebendo dados (RX/TX ativos).
