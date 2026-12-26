; ace405api.inc — EQU-адреса API монитора ACdE v4.05-api.
; Подключение: скопировать в шапку своей программы или использовать
; как справочник адресов (monitor_ACdE_v4.05_api.hex, 26.12.2026).

; ---- Векторные вызовы (однобайтовые RST-опкоды) ----
; RST 1 (CFh) -> TX_HEX8, RST 2 (D7h) -> TX_STR,
; RST 3 (DFh) -> TX_BYTE, RST 4 (E7h) -> RX_BYTE

; ---- CALL-точки ----
TX_BYTE     EQU 0846h          ; A -> UART 4800
TX_STR      EQU 082Fh          ; HL = строка 00h
TX_HEX8     EQU 05F5h          ; A -> 2 HEX-симв.
TX_HEX16    EQU 085Ah          ; HL -> 4 HEX-симв.
TX_CRLF     EQU 0839h          ; CR LF
RX_BYTE     EQU 0800h          ; -> A (блокирующий)
RX_LINE     EQU 08ACh           ; HL = буфер, C = ёмкость
PARSE_HEX16 EQU 0598h          ; HL = текст -> DE, CY = ошибка
PARSE_HEX8  EQU 05C1h          ; HL = текст -> B, CY = ошибка
GET_TICKS   EQU 0865h          ; -> HL = тики (150.0077 Гц)
RESET_TICKS EQU 0874h          ; тики = 0
DELAY_1MS   EQU 087Eh          ; пауза 0.999 мс
DELAY_MS    EQU 088Dh          ; DE = мс
DUMP_MEM    EQU 0899h          ; HL = адрес, DE = длина
RUN_RAMTEST_CORE EQU 08FBh     ; Z = 1 годно / Z = 0 сбой
BEEP_OK     EQU 0B3Ch          ; ~120 мс
BEEP_ERR    EQU 0B41h          ; ~400 мс
BEEP_CLICK  EQU 0B22h          ; ~36 мс
SHOW_ADDR_DIGS EQU 09F8h       ; ADDRH:ADDRL -> LD1
SHOW_BYTE_DIGS  EQU 0A2Dh      ; ADDRL+BYTEBUF -> LD1
API_INIT_ENV   EQU 08D5h       ; подготовка среды (SIM_TIM + EI)
