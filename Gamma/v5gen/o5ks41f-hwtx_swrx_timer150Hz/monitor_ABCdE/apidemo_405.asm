; =====================================================================
; apidemo v1.0 - демонстрация API монитора ACdE v4.05-api.
; Загрузка: вставить apidemo_405.hex в терминал монитора, затем "G 8000".
; Программа: приветствие, печать HEX-значений, чтение системного времени
; (тики 150 Гц), пауза, дамп памяти через API, обратный отсчёт, бипер.
; В конце RET: монитор печатает OK и возвращается в командный режим.
;
; Использует API:
;   RST 2 (TX_STR), RST 1 (TX_HEX8), RST 3 (TX_BYTE)
;   CALL: TX_CRLF, TX_HEX16, GET_TICKS, RESET_TICKS, DELAY_MS,
;         DUMP_MEM, BEEP_OK, API_INIT_ENV
; =====================================================================

; ---- Константы API монитора v4.05-api (адреса из листинга) ----
TX_CRLF     EQU 0839h          ; CR LF в терминал
TX_HEX16    EQU 085Ah          ; печать HL как 4 HEX-симв.
GET_TICKS   EQU 0865h          ; HL = системные тики (150.0077 Гц)
RESET_TICKS EQU 0874h          ; TICKH:TICKL = 0
DELAY_MS    EQU 088Dh          ; DE = пауза в мс
DUMP_MEM    EQU 0899h          ; HL=адрес, DE=длина
BEEP_OK     EQU 0B3Ch          ; короткий сигнал OK
API_INIT_ENV EQU 08D5h         ; подготовка среды (DI, маски, тики=0)

        ORG 8000h

START_DEMO:
        CALL API_INIT_ENV       ; DI, LD1 выкл, тики 0, маски SAFE

        ; --- 1. Приветствие через RST 2 (TX_STR) ---
        LXI H, MSG_HI
        RST 2                   ; строка "ACdE v4.05 API demo"

        ; --- 2. Числа: счёт 0..9 в HEX и ASCII ---
        LXI H, MSG_NUM
        RST 2
        MVI B, 00h              ; счётчик
NUM_LOOP:
        MOV A, B
        RST 1                   ; TX_HEX8: байт как 2 HEX-симв.
        MVI A, ' '
        RST 3                   ; TX_BYTE: пробел
        INR B
        MOV A, B
        CPI 0Ah
        JC NUM_LOOP
        CALL TX_CRLF

        ; --- 3. Системное время: пауза 500 мс, затем тики ---
        LXI H, MSG_T0
        RST 2
        CALL GET_TICKS          ; HL = тики с начала программы
        CALL TX_HEX16           ; печать HL в HEX
        CALL TX_CRLF

        LXI D, 03E8h            ; 1000 мс пауза
        CALL DELAY_MS
        LXI H, MSG_T1
        RST 2
        CALL GET_TICKS
        CALL TX_HEX16
        CALL TX_CRLF
        ; Ожидание: 1000 мс при 150.0077 Гц = 150 тиков (0x0096)
        ; Печатаем десятичную интерпретацию: HL/150 слов/с - в док.

        ; --- 4. Дамп первых 32 байт собственной программы ---
        LXI H, MSG_DMP
        RST 2
        LXI H, 8000h            ; начало демо-программы в ОЗУ
        LXI D, 0020h            ; 32 байта
        CALL DUMP_MEM           ; HL = конец, формат как у команды D

        ; --- 5. Обратный отсчёт 3..1 с бипами ---
        MVI B, 03h
CNT_LP: PUSH B
        MVI A, '0'
        ADD B                   ; '0'+3, '0'+2, '0'+1
        RST 3                   ; цифра в терминал
        CALL BEEP_OK            ; ~120 мс бип
        LXI D, 00FAh            ; 250 мс
        CALL DELAY_MS
        POP B
        DCR B
        JNZ CNT_LP
        CALL TX_CRLF

        ; --- 6. Прощание и возврат в монитор ---
        LXI H, MSG_BYE
        RST 2
        CALL BEEP_OK
        RET                     ; -> RET_FROM_USER монитора -> "OK"

; ---- Строки (00h-терминатор) ----
MSG_HI:  DB 'ACdE v4.05 API demo', 0Dh, 0Ah, 00h
MSG_NUM: DB 'HEX 0..9: ', 00h
MSG_T0:  DB 'ticks@t0: ', 00h
MSG_T1:  DB 'ticks@+1s: ', 00h
MSG_DMP: DB 'dump 8000h..801Fh:', 0Dh, 0Ah, 00h
MSG_BYE: DB 'demo done', 0Dh, 0Ah, 00h

        END
