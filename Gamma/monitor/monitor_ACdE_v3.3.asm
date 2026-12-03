; =====================================================================
; Монитор ACdE v3.3 для комплекса cpld_8085 (XC95108, CPU 3.125 МГц)
; v3.3 - исправления полевых дефектов o4b (03.12.2026):
;   - терминал больше не отбирает дисплей/клавиатуру: TERM_SLICE в
;     главном цикле мультиплексирует индикатор и опрашивает SID;
;   - детектор терминала по полярности RIM исправлен (был JNZ на покой);
;   - RX_WAIT_IDLE исправлен (JM->JNC), первый символ команды не портится;
;   - hex-параметры переменной длины (1-4 цифры), счётчик дампа 16 бит,
;     последняя строка дампа = остаток; hex-цифры в ОБОИХ регистрах.
; ПОД ДИЗАЙН R_o4b (88 МЦ): колонки клавиатуры совмещены с разрядами
; дисплея (col[i] = ~dig[i]) - СКАН КЛАВИАТУРЫ ИДЁТ В ОКНЕ ГОРЕНИЯ
; РАЗРЯДА: строка колонки c снимается между OUT 02h (разряд c) и
; погасанием. Порт колонок упразднён.
; Порты v3.2:
;   OUT 01h (SEGP): сегменты LD1 (D0=a..D6=g, D7=dp, 0 = горит)
;   OUT 02h (DIGP): разряды LD1 И колонки скана (07h=левый, 0Bh, 0Dh,
;                   0Eh=правый; 0 в бите = разряд горит = колонка '1')
;   OUT 04h (KBP) : D7 = SND (P67); чтение IN 04h: D4..D0 = ряды
;                   ('1' = нажата, колонка = горящий разряд)
;   SID / SOD     : UART 4800 бод (8N1) - терминальные команды:
;     D aaaa ss   - дамп памяти (строки по 16 байт: "aaaa: bb ...")
;     M aaaa      - затем пары hex-байтов через пробел, CR - конец
;     E aaaa      - запуск с адреса (возврат в монитор по RET)
;     L           - загрузчик Intel HEX (как по клавише 'b')
;     R           - выход терминала в меню
;   Перед ПЕРВОЙ командой нажать Enter (символ пробуждения глотается)
; =====================================================================

SEGP    EQU 01h             ; Сегменты LD1 (активный 0)
DIGP    EQU 02h             ; Разряды LD1 (активный 0: 07h, 0Bh, 0Dh, 0Eh)
KBP     EQU 04h             ; OUT: D3..D0=колонки, D7=SND; IN: D4..D0=ряды

; ---- Тайминги CPU 3.125 МГц (T = 320 нс) ----
RXHB    EQU 19              ; Полбита 4800 бод (~103 мкс)
RXFB    EQU 41              ; Точный интервал бита 4800 бод (оригинал v2.0.1)
TXFB    EQU 41              ; Полный бит передачи 4800 бод (~208 мкс)

; ---- Коды клавиш ----
K_ENT   EQU 10h             ; Enter (row3, col3)
K_F1    EQU 11h             ; F1    (row4, col1) - Меню
K_F2    EQU 12h             ; F2    (row4, col2) - Показ адреса
K_NONE  EQU 0FFh            ; Нет нажатия

; ---- Состояния монитора ----
ST_MENU EQU 00h             ; Главное меню "ACdE"
ST_ADDR EQU 01h             ; Ввод 4 цифр адреса
ST_PROG EQU 02h             ; Ввод 2 цифр байта данных (Code)
ST_VIEW EQU 03h             ; Просмотр байта по адресу (Dump/View)
ST_SHOW EQU 04h             ; Временный показ адреса (F2)

; ---- Переменные и буфер строки HEX в верху ОЗУ (FF00h..FFFFh) ----
HEXBUF  EQU 0FF00h          ; Буфер приёма одной строки Intel HEX (до 128 Б)
SP0     EQU 0FFE0h          ; Дно стека монитора (растёт вниз от FFE0h)
STATE   EQU 0FFE2h          ; Текущее состояние ST_MENU..ST_SHOW
PREVST  EQU 0FFE3h          ; Предыдущее состояние для возврата из F2
ADDRH   EQU 0FFE4h          ; Рабочий адрес (старший байт)
ADDRL   EQU 0FFE5h          ; Рабочий адрес (младший байт)
NIBCNT  EQU 0FFE6h          ; Счётчик введённых тетрад (0..4)
BYTEBUF EQU 0FFE7h          ; Буфер вводимого байта данных
DIG0    EQU 0FFE8h          ; Глиф крайнего левого разряда (прямой: 1=горит)
DIG1    EQU 0FFE9h          ; Глиф 2-го разряда
DIG2    EQU 0FFEAh          ; Глиф 3-го разряда
DIG3    EQU 0FFEBh          ; Глиф крайнего правого разряда
LASTKEY EQU 0FFECh          ; Последняя зафиксированная клавиша (антидребезг)
LBPC    EQU 0FFEFh          ; Счётчик байт в записи HEX
LSUM    EQU 0FFF1h          ; Контрольная сумма записи HEX
LTY     EQU 0FFF2h          ; Тип записи HEX
KBUF    EQU 0FFF3h          ; Строки колонок 0..3 (сняты в окнах разрядов)
RAMLO   EQU 8000h           ; RAM-тест: нижняя граница ОЗУ
RTENDH  EQU 0FFh            ; RAM-тест: старший байт ВЕРХНЕЙ границы (исключ.)

; =====================================================================
        ORG 0000h
        JMP START

        ORG 0008h
        RET
        ORG 0010h
        RET
        ORG 0018h
        RET
        ORG 0020h
        RET
        ORG 0024h
        RET
        ORG 0028h
        RET
        ORG 0030h
        RET
        ORG 0038h
        RET

; =====================================================================
; Таблицы глифов, раскладки клавиатуры и строк UART
; =====================================================================
        ORG 0044h

GTBL:   DB 3Fh, 06h, 5Bh, 4Fh, 66h, 6Dh, 7Dh, 07h
        DB 7Fh, 6Fh, 77h, 7Ch, 39h, 5Eh, 79h, 71h

KEYTBL: DB 0Ah, 0Bh, 0Ch, 0Dh   ; row0: A  B  C  D
        DB 07h, 08h, 09h, 0Eh   ; row1: 7  8  9  E
        DB 04h, 05h, 06h, 0Fh   ; row2: 4  5  6  F
        DB 01h, 02h, 03h, 10h   ; row3: 1  2  3  Enter (10h)
        DB 00h, 11h, 12h, 0FFh  ; row4: 0  F1 (11h)  F2 (12h)  --

RAMPAT: DB 00h, 3Fh
        DB 0FFh, 71h
        DB 55h, 6Dh
        DB 0AAh, 77h
        DB 01h, 3Fh         ; ходовые '1': 01,02,04,...,80
        DB 02h, 3Fh
        DB 04h, 3Fh
        DB 08h, 3Fh
        DB 10h, 3Fh
        DB 20h, 3Fh
        DB 40h, 3Fh
        DB 80h, 3Fh
        DB 0FEh, 3Fh        ; ходовые '0': FE,FD,FB,...,7F
        DB 0FDh, 3Fh
        DB 0FBh, 3Fh
        DB 0F7h, 3Fh
        DB 0EFh, 3Fh
        DB 0DFh, 3Fh
        DB 0BFh, 3Fh
        DB 7Fh, 3Fh

TXBAN:  DB 0Dh, 0Ah, 'ACdE v3.2', 0Dh, 0Ah, 00h
TXOK:   DB 0Dh, 0Ah, 'OK', 0Dh, 0Ah, 00h
TXERR:  DB 0Dh, 0Ah, 'ERR', 0Dh, 0Ah, 00h
TXGO:   DB 0Dh, 0Ah, 'GO', 0Dh, 0Ah, 00h

; =====================================================================
; Старт монитора
; =====================================================================
        ORG 0100h

START:
        DI
        LXI SP, SP0
        MVI A, 0Fh
        OUT DIGP            ; Гасим индикатор
        XRA A
        OUT KBP             ; Выключаем колонки и звук
        STA ADDRL
        MVI A, 80h          ; Стартовый рабочий адрес = 8000h
        STA ADDRH
        MVI A, K_NONE
        STA LASTKEY

        MVI A, 0C0h         ; Линия покоя UART: SDE=1, SOD=1
        SIM
        CALL BEEP_OK        ; Короткий приветственный сигнал
        LXI H, TXBAN
        CALL TX_STR         ; Отправляем "ACdE v3.1" в терминал (4800 бод)
        CALL ENTER_MENU     ; Переходим в меню "ACdE"

; =====================================================================
; Главный цикл монитора
; =====================================================================
MAIN_LOOP:
        CALL TERM_SLICE     ; v3.3: мультиплекс 4 колонок (~0.5мс каждая) +
                            ; съём строк КБ (KBUF) + опрос SID каждые ~11мкс
        JNC TERM_HIT        ; CY=1 -> старт-бит RX: терминальный байт
        CALL SCAN_KEY       ; Разбор KBUF: колонка = окно разряда
        CPI K_NONE
        JZ MAIN_NO_KEY

        MOV B, A
        PUSH B
        CALL BEEP_CLICK
        POP B

        MOV A, B
        CPI K_F1
        JZ DO_F1
        CPI K_F2
        JZ DO_F2

        LDA STATE
        CPI ST_MENU
        JZ HND_MENU
        CPI ST_ADDR
        JZ HND_ADDR
        CPI ST_PROG
        JZ HND_PROG
        CPI ST_VIEW
        JZ HND_VIEW
        CPI ST_SHOW
        JZ HND_SHOW
        JMP MAIN_LOOP

MAIN_NO_KEY:
        JMP MAIN_LOOP       ; v3.3 (P1): авто-вход в терминал по уровню
                            ; линии УДАЛЁН - он срабатывал на покой (SID=1)
                            ; и делал кнопки/дисплей недоступными. Терминал
                            ; обнаруживается старт-битом в TERM_SLICE.

DO_F1:
        CALL ENTER_MENU
        JMP MAIN_LOOP

DO_F2:
        LDA STATE
        CPI ST_SHOW
        JZ MAIN_LOOP
        STA PREVST
        MVI A, ST_SHOW
        STA STATE
        CALL SHOW_ADDR_DIGS
        JMP MAIN_LOOP

; ---- 1. Главное меню "ACdE" ----
ENTER_MENU:
        MVI A, ST_MENU
        STA STATE
        MVI A, 77h          ; 'A'
        STA DIG0
        MVI A, 39h          ; 'C'
        STA DIG1
        MVI A, 5Eh          ; 'd'
        STA DIG2
        MVI A, 79h          ; 'E'
        STA DIG3
        RET

HND_MENU:
        MOV A, B
        CPI 0Ah             ; 'A' -> Ввод адреса
        JZ GO_ADDR
        CPI 0Ch             ; 'C' -> Ввод кода
        JZ GO_PROG
        CPI 0Dh             ; 'd' -> Просмотр памяти
        JZ GO_VIEW
        CPI 0Eh             ; 'E' -> Запуск программы (GO)
        JZ GO_EXEC
        CPI 0Bh             ; 'b' -> Загрузчик Intel HEX (4800 бод)
        JZ GO_HEXLOAD
        CPI 0Fh             ; 'F' -> Встроенный RAM-тест
        JZ GO_RAMTEST
        JMP MAIN_LOOP

; ---- 2. Ввод 4-значного HEX-адреса ----
GO_ADDR:
        MVI A, ST_ADDR
        STA STATE
        XRA A
        STA NIBCNT
        CALL SHOW_ADDR_DIGS
        JMP MAIN_LOOP

HND_ADDR:
        MOV A, B
        CPI K_ENT
        JZ ADDR_DONE
        CPI 10h
        JNC MAIN_LOOP

        LDA ADDRL
        MOV L, A
        LDA ADDRH
        MOV H, A
        DAD H
        DAD H
        DAD H
        DAD H
        MOV A, L
        ORA B
        STA ADDRL
        MOV A, H
        STA ADDRH

        CALL SHOW_ADDR_DIGS
        JMP MAIN_LOOP

ADDR_DONE:
        CALL ENTER_PROG
        JMP MAIN_LOOP

; ---- 3. Ввод/изменение кодов в ОЗУ ----
GO_PROG:
        CALL ENTER_PROG
        JMP MAIN_LOOP

ENTER_PROG:
        MVI A, ST_PROG
        STA STATE
        XRA A
        STA NIBCNT
        CALL LOAD_CUR_BYTE
        CALL SHOW_BYTE_DIGS
        RET

HND_PROG:
        MOV A, B
        CPI K_ENT
        JZ PROG_COMMIT
        CPI 10h
        JNC MAIN_LOOP

        LDA NIBCNT
        ORA A
        JNZ PROG_SECOND_NIB
        MOV A, B
        STA BYTEBUF
        MVI A, 1
        STA NIBCNT
        CALL SHOW_BYTE_DIGS
        JMP MAIN_LOOP

PROG_SECOND_NIB:
        LDA BYTEBUF
        RLC
        RLC
        RLC
        RLC
        ANI 0F0h
        ORA B
        STA BYTEBUF
        XRA A
        STA NIBCNT
        CALL SHOW_BYTE_DIGS
        JMP MAIN_LOOP

PROG_COMMIT:
        LDA ADDRL
        MOV L, A
        LDA ADDRH
        MOV H, A
        LDA BYTEBUF
        MOV M, A
        CMP M
        JNZ PROG_ERR

        INX H
        MOV A, L
        STA ADDRL
        MOV A, H
        STA ADDRH
        CALL ENTER_PROG
        JMP MAIN_LOOP

PROG_ERR:
        MVI A, 79h          ; 'E'
        STA DIG0
        MVI A, 50h          ; 'r'
        STA DIG1
        STA DIG2
        XRA A
        STA DIG3
        CALL BEEP_ERR
        JMP MAIN_LOOP

; ---- 4. Просмотр памяти ----
GO_VIEW:
        MVI A, ST_VIEW
        STA STATE
        CALL LOAD_CUR_BYTE
        CALL SHOW_BYTE_DIGS
        JMP MAIN_LOOP

HND_VIEW:
        MOV A, B
        CPI K_ENT
        JNZ MAIN_LOOP
        LDA ADDRL
        MOV L, A
        LDA ADDRH
        MOV H, A
        INX H
        MOV A, L
        STA ADDRL
        MOV A, H
        STA ADDRH
        CALL LOAD_CUR_BYTE
        CALL SHOW_BYTE_DIGS
        JMP MAIN_LOOP

; ---- 5. Показ адреса по F2 ----
HND_SHOW:
        MOV A, B
        CPI K_ENT
        JNZ MAIN_LOOP
        LDA PREVST
        CPI ST_PROG
        JZ GO_PROG
        CPI ST_VIEW
        JZ GO_VIEW
        CALL ENTER_MENU
        JMP MAIN_LOOP

; ---- 6. Выполнение программы пользователя (E = GO) ----
GO_EXEC:
        MVI A, 0Fh
        OUT DIGP
        XRA A
        OUT KBP
        LDA ADDRL
        MOV L, A
        LDA ADDRH
        MOV H, A
        LXI D, RET_FROM_USER
        PUSH D
        PCHL

RET_FROM_USER:
        DI
        LXI SP, SP0
        MVI A, 0C0h
        SIM
        CALL BEEP_OK
        CALL ENTER_MENU
        JMP MAIN_LOOP
; =====================================================================
; 7. Загрузчик Intel HEX через SID/SOD (4800 бод, 8N1) — клавиша 'b'
; =====================================================================
GO_HEXLOAD:
        MVI A, 0Fh
        OUT DIGP            ; Гасим индикатор на время приёма HEX
        MVI A, '>'          ; Сигнал готовности в терминал ПК
        CALL TX_BYTE

HEX_WAIT_COLON:
        CALL RX_BYTE
        CPI ':'
        JNZ HEX_WAIT_COLON

        ; Быстро принимаем все ASCII-символы строки в буфер HEXBUF (FF00h) до CR/LF
        LXI H, HEXBUF
HEX_RCV_LINE:
        CALL RX_BYTE
        CPI 0Dh             ; Конец строки CR?
        JZ HEX_LINE_END
        CPI 0Ah             ; Или LF?
        JZ HEX_LINE_END
        MOV M, A            ; Кладём символ в буфер
        INX H
        MOV A, L
        CPI 7Fh             ; Защита от переполнения буфера (макс. 127 символов)
        JNZ HEX_RCV_LINE

HEX_LINE_END:
        MVI M, 00h          ; Нуль-терминатор в конце принятой строки
        LXI H, HEXBUF       ; Указатель чтения из буфера HEXBUF
        XRA A
        STA LSUM

        CALL BUF_HEX_BYTE   ; Длина данных (LL)
        STA LBPC
        MOV B, A
        LDA LSUM
        ADD B
        STA LSUM

        CALL BUF_HEX_BYTE   ; Старший байт адреса (AA)
        STA ADDRH
        MOV B, A
        LDA LSUM
        ADD B
        STA LSUM

        CALL BUF_HEX_BYTE   ; Младший байт адреса (AA)
        STA ADDRL
        MOV B, A
        LDA LSUM
        ADD B
        STA LSUM

        CALL BUF_HEX_BYTE   ; Тип записи (TT)
        STA LTY
        MOV B, A
        LDA LSUM
        ADD B
        STA LSUM

        LDA ADDRL
        MOV E, A
        LDA ADDRH
        MOV D, A            ; DE = целевой адрес записи в ОЗУ

        LDA LBPC
        ORA A
        JZ HEX_READ_CHK
        MOV C, A            ; C = счётчик байт

HEX_DATA_LOOP:
        CALL BUF_HEX_BYTE   ; Читаем байт данных из буфера
        STAX D              ; Записываем в ОЗУ по адресу DE
        INX D
        MOV B, A
        LDA LSUM
        ADD B
        STA LSUM
        DCR C
        JNZ HEX_DATA_LOOP

HEX_READ_CHK:
        CALL BUF_HEX_BYTE   ; Читаем байт контрольной суммы (CC)
        MOV B, A
        LDA LSUM
        ADD B
        JNZ HEX_ERR

        MVI A, '.'          ; Точка прогресса после успешной строки
        CALL TX_BYTE

        LDA LTY
        CPI 01h             ; Запись EOF (:00000001FF)?
        JNZ HEX_WAIT_COLON

        MVI A, 3Fh          ; "0000" на индикатор
        STA DIG0
        STA DIG1
        STA DIG2
        STA DIG3
        MVI A, ST_SHOW
        STA STATE
        LXI H, TXOK
        CALL TX_STR
        CALL BEEP_OK
        JMP MAIN_LOOP

HEX_ERR:
        MVI A, 0Dh
        CALL TX_BYTE
        MVI A, 0Ah
        CALL TX_BYTE
        LXI H, HEXBUF       ; Выводим принятую строку из буфера в терминал
HERR_LP:
        MOV A, M
        ORA A
        JZ HERR_END
        CALL TX_BYTE
        INX H
        JMP HERR_LP
HERR_END:
        MVI A, 79h          ; "Err " на индикатор
        STA DIG0
        MVI A, 50h
        STA DIG1
        STA DIG2
        XRA A
        STA DIG3
        MVI A, ST_SHOW
        STA STATE
        LXI H, TXERR
        CALL TX_STR
        CALL BEEP_ERR
        JMP MAIN_LOOP

; Извлечение 2 ASCII-символов из буфера (HL) и сборка в байт A
BUF_HEX_BYTE:
        MOV A, M
        INX H
        CALL ASCII_TO_NIB
        RLC
        RLC
        RLC
        RLC
        ANI 0F0h
        MOV B, A
        MOV A, M
        INX H
        CALL ASCII_TO_NIB
        ORA B
        RET

ASCII_TO_NIB:
        SUI '0'
        CPI 10
        RC
        SUI 7
        ANI 0Fh
        RET

; Программный приём 1 байта через SID (4800 бод @ 3.125 МГц, RXFB = 41)
RX_BYTE:
        RIM
        ORA A
        JM RX_BYTE          ; Ждём старт-бит (SID == 0)

        MVI D, RXHB         ; Ждём середину старт-бита (~103 мкс)
RX_HLP: DCR D
        JNZ RX_HLP

        RIM
        ORA A
        JM RX_BYTE          ; Защита от ложного старта

        MVI C, 8            ; Принимаем 8 бит (LSB first)
        MVI E, 00h
RX_BLP: MVI D, RXFB         ; Точный интервал 1 бита (41 итерация)
RX_FLP: DCR D
        JNZ RX_FLP

        RIM
        ANI 80h             ; Выделяем принятый бит в позиции 7
        MOV B, A
        MOV A, E
        ORA A               ; Обнуляем перенос CY = 0
        RAR                 ; Логический сдвиг вправо на 1 бит (бит 7 = 0)
        ORA B               ; Вставляем новый бит в позицию 7
        MOV E, A
        DCR C
        JNZ RX_BLP

        MVI D, RXHB         ; Ждём середину стоп-бита (~103 мкс)
RX_SLP: DCR D
        JNZ RX_SLP
        MOV A, E
        RET

; Программная передача строки (HL) и байта (A) через SOD (4800 бод @ 3.125 МГц)
TX_STR:
        MOV A, M
        ORA A
        RZ
        CALL TX_BYTE
        INX H
        JMP TX_STR

TX_BYTE:
        MOV E, A
        MVI A, 40h          ; Старт-бит: SDE=1, SOD=0
        SIM
        CALL BIT_DLY_4800

        MVI C, 8
TX_BLP: MOV A, E
        RRC
        MOV E, A
        MVI A, 40h
        JNC TX_BIT0
        MVI A, 0C0h
TX_BIT0:
        SIM
        CALL BIT_DLY_4800
        DCR C
        JNZ TX_BLP

        MVI A, 0C0h         ; Стоп-бит: SDE=1, SOD=1
        SIM
        CALL BIT_DLY_4800
        RET

BIT_DLY_4800:
        MVI D, TXFB
BD48_L: DCR D
        JNZ BD48_L
        RET

; =====================================================================
; 8. Встроенный RAM-тест ОЗУ (8000h..FEFFh) — клавиша 'F'
; =====================================================================
GO_RAMTEST:
        MVI A, 0Fh
        OUT DIGP

        LXI D, RAMPAT
        MVI C, 16

RT_PAT_LOOP:
        LDAX D
        MOV B, A
        INX D
        LDAX D
        INX D
        PUSH D
        PUSH B

        LXI H, RAMLO
RT_WR:  MOV M, B
        INX H
        MOV A, H
        CPI RTENDH
        JNZ RT_WR

        LXI H, RAMLO
RT_RD:  MOV A, M
        CMP B
        JNZ RT_FAIL
        INX H
        MOV A, H
        CPI RTENDH
        JNZ RT_RD

        POP B
        POP D
        DCR C
        JNZ RT_PAT_LOOP

        ; ---- подтест v3.2: СЛОВА 16 бит - в каждую чётную ячейку пишется
        ;      слово-счётчик (пара байтов), затем вся ОЗУ сверяется.
        ;      Ловит сбои чётных/нечётных ячеек и перепутывание байтов ----
        LXI B, RAMLO        ; BC = слово данных (свой счётчик)
        LXI H, RAMLO        ; HL = адрес записи
RTW_WR: MOV A, H
        CPI RTENDH
        JZ RTW_WRD
        MOV M, C            ; младший байт слова
        INX H
        MOV M, B            ; старший байт слова
        INX H
        INX B
        JMP RTW_WR
RTW_WRD:
        LXI B, RAMLO
        LXI H, RAMLO
RTW_RD: MOV A, H
        CPI RTENDH
        JZ RTW_OK
        MOV A, M
        CMP C               ; младший
        JNZ RT_FAIL
        INX H
        MOV A, M
        CMP B               ; старший
        JNZ RT_FAIL
        INX H
        INX B
        JMP RTW_RD
RTW_OK:
        MVI A, 73h          ; 'P'
        STA DIG0
        MVI A, 77h          ; 'A'
        STA DIG1
        MVI A, 6Dh          ; 'S'
        STA DIG2
        STA DIG3
        MVI A, ST_SHOW
        STA STATE
        CALL BEEP_OK
        JMP MAIN_LOOP

RT_FAIL:
        POP B
        POP D
        MVI A, 71h          ; 'F'
        STA DIG0
        MVI A, 77h          ; 'A'
        STA DIG1
        MVI A, 06h          ; 'I'
        STA DIG2
        MVI A, 38h          ; 'L'
        STA DIG3
        MVI A, ST_SHOW
        STA STATE
        CALL BEEP_ERR
        JMP MAIN_LOOP

; =====================================================================
; Дисплей LD1 (07h = левый, 0Bh, 0Dh, 0Eh = правый), клавиатура и звук
; =====================================================================
SHOW_ADDR_DIGS:
        LDA ADDRH
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL NIB_TO_GLYPH
        STA DIG0

        LDA ADDRH
        ANI 0Fh
        CALL NIB_TO_GLYPH
        STA DIG1

        LDA ADDRL
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL NIB_TO_GLYPH
        STA DIG2

        LDA ADDRL
        ANI 0Fh
        CALL NIB_TO_GLYPH
        STA DIG3
        RET

SHOW_BYTE_DIGS:
        LDA ADDRL
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL NIB_TO_GLYPH
        STA DIG0

        LDA ADDRL
        ANI 0Fh
        CALL NIB_TO_GLYPH
        ORI 80h
        STA DIG1

        LDA BYTEBUF
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL NIB_TO_GLYPH
        STA DIG2

        LDA BYTEBUF
        ANI 0Fh
        CALL NIB_TO_GLYPH
        STA DIG3
        RET

LOAD_CUR_BYTE:
        LDA ADDRL
        MOV L, A
        LDA ADDRH
        MOV H, A
        MOV A, M
        STA BYTEBUF
        RET

NIB_TO_GLYPH:
        LXI H, GTBL
        ADD L
        MOV L, A
        JNC NTG_NC
        INR H
NTG_NC: MOV A, M
        RET

REFRESH_DISP:
        ; v3.2: в окне горения каждого разряда разряд c = колонка скана c
        ; (col[i]=~dig[i] в o4b) - снимаем IN 04h сразу после OUT 02h.
        MVI A, 0Fh
        OUT DIGP
        LDA DIG0
        CMA
        OUT SEGP
        MVI A, 07h          ; Крайний левый разряд = колонка 3
        OUT DIGP
        IN KBP              ; Строки колонки 3
        ANI 1Fh
        STA KBUF+3
        CALL DLY_1MS

        MVI A, 0Fh
        OUT DIGP
        LDA DIG1
        CMA
        OUT SEGP
        MVI A, 0Bh          ; 2-й разряд слева = колонка 2
        OUT DIGP
        IN KBP              ; Строки колонки 2
        ANI 1Fh
        STA KBUF+2
        CALL DLY_1MS

        MVI A, 0Fh
        OUT DIGP
        LDA DIG2
        CMA
        OUT SEGP
        MVI A, 0Dh          ; 3-й разряд слева = колонка 1
        OUT DIGP
        IN KBP              ; Строки колонки 1
        ANI 1Fh
        STA KBUF+1
        CALL DLY_1MS

        MVI A, 0Fh
        OUT DIGP
        LDA DIG3
        CMA
        OUT SEGP
        MVI A, 0Eh          ; Крайний правый разряд = колонка 0
        OUT DIGP
        IN KBP              ; Строки колонки 0
        ANI 1Fh
        STA KBUF+0
        CALL DLY_1MS

        MVI A, 0Fh
        OUT DIGP
        RET

DLY_1MS:
        MVI A, 80h
D1M_L:  DCR A
        JNZ D1M_L
        RET

SCAN_KEY:
        ; v3.2: строки уже сняты в окнах разрядов (KBUF[0..3]).
        ; Порядок колонок прежний: колонка 0 = бит 0 (разряд 0Eh).
        MVI C, 00h

SK_COL: LDA KBUF
        MOV B, A
        LDA KBUF+1
        ORA B
        MOV B, A
        LDA KBUF+2
        ORA B
        MOV B, A
        LDA KBUF+3
        ORA B               ; B = есть ли нажатия вообще
        JNZ SK_SCAN
        MVI A, K_NONE
        STA LASTKEY
        RET

SK_SCAN:
        LXI H, KBUF         ; HL = KBUF + C (строки колонки C)
        MOV A, C
        ADD L
        MOV L, A
        MOV A, M
        ANI 1Fh
        JNZ SK_HIT
        INR C
        MOV A, C
        CPI 4
        JNZ SK_SCAN
        MVI A, K_NONE
        STA LASTKEY
        RET

SK_HIT:
        MVI E, 00h
SK_ROW: RRC
        JC SK_FOUND
        INR E
        JMP SK_ROW

SK_FOUND:
        MOV A, E
        ADD A
        ADD A
        ADD C
        LXI H, KEYTBL
        ADD L
        MOV L, A
        JNC SK_NC
        INR H
SK_NC:  MOV D, M

        LDA LASTKEY
        CMP D
        MVI A, K_NONE
        RZ

        MOV A, D
        STA LASTKEY
        RET

BEEP_CLICK:
        MVI C, 18
BC_LP:  MVI A, 80h
        OUT KBP
        CALL DLY_1MS
        XRA A
        OUT KBP
        CALL DLY_1MS
        DCR C
        JNZ BC_LP
        RET

BEEP_OK:
        MVI C, 60
        JMP BC_LP

BEEP_ERR:
        MVI C, 200
        JMP BC_LP
; =====================================================================
; 9. Терминал (v3.3): команды D/M/E/L/R, 4800 бод 8N1.
; Отдельного терминального режима НЕТ (P2): дисплей и клавиатура
; мультиплексируются всегда. Вход терминального байта - старт-бит,
; пойманный TERM_SLICE в тихом цикле главного цикла. Эхо каждого
; символа. Строки ответа завершаются CRLF. Hex-цифры 1..4, в обоих
; регистрах; счётчик дампа 16 бит; последняя строка = остаток.
; =====================================================================
TERM_HIT:
        CALL RX_WAIT_IDLE   ; P3: >=2 бит покоя - глитч подключения не
                            ; превращается в ложную синхронизацию кадра
        CALL RX_BYTE
        CALL TX_BYTE        ; Эхо
        CPI 'D'
        JZ CMD_DUMP
        CPI 'M'
        JZ CMD_MOD
        CPI 'E'
        JZ CMD_EXEC
        CPI 'L'
        JZ GO_HEXLOAD       ; L: загрузчик Intel HEX (как клавиша 'b')
        CPI 'R'
        JZ TERM_R
        JMP MAIN_LOOP       ; прочие символы игнорируем
TERM_R:
        LXI H, TXOK
        CALL TX_STR
        JMP MAIN_LOOP

; ---- D аааа сссс: дамп "aaaa: YY ...", последняя строка = остаток ----
CMD_DUMP:
        CALL RX_VAR4        ; HL = начальный адрес
        PUSH H
        CALL RX_VAR4        ; HL = счётчик байт (16 бит, P4)
        MOV E, L
        MOV D, H            ; DE = счётчик
        POP H
        CALL TX_CRLF
DUMP_LP:
        MOV A, D
        ORA E
        JZ DUMP_END
        MOV A, D            ; длина строки = min(16, DE)
        ORA A
        JNZ DUMP_L16
        MOV A, E
        CPI 16
        JC DUMP_LE
DUMP_L16:
        MVI B, 16
        JMP DUMP_LGO
DUMP_LE:
        MOV B, A            ; B = остаток (2..15)
DUMP_LGO:
        MOV C, B            ; C = длина строки
        CALL TX_ADDR        ; "XXXX: "
DUMP_LINE:
        MOV A, M
        CALL TX_HEX2
        CALL TX_SP
        INX H
        DCR B
        JNZ DUMP_LINE
        CALL TX_CRLF
        MOV A, E            ; DE -= C
        SUB C
        MOV E, A
        MOV A, D
        SBI 0
        MOV D, A
        JMP DUMP_LP
DUMP_END:
        JMP MAIN_LOOP

; ---- M ааа + пары байт через пробел, CR - конец ----
CMD_MOD:
        CALL RX_VAR4        ; HL = адрес (CR съеден как терминатор)
MOD_LP:
        CALL RX_BYTE
        CPI 0Dh
        JZ MOD_END
        CPI ' '
        JZ MOD_LP
        CALL ASCII_TO_NIB
        RLC
        RLC
        RLC
        RLC
        ANI 0F0h
        MOV D, A
        CALL RX_BYTE
        CALL ASCII_TO_NIB
        ORA D
        MOV M, A
        INX H
        JMP MOD_LP
MOD_END:
        LXI H, TXOK
        CALL TX_STR
        JMP MAIN_LOOP

; ---- E аааа: запуск с адреса; возврат в монитор по RET ----
CMD_EXEC:
        CALL RX_VAR4
        CALL TX_CRLF
        LXI D, TERM_RET
        PUSH D
        PCHL
TERM_RET:
        DI
        LXI SP, SP0
        MVI A, 0C0h         ; SOD=1, SDE=1 (покой UART)
        SIM
        LXI H, TXGO
        CALL TX_STR
        JMP MAIN_LOOP

; ---- приём HEX-параметров (v3.3, P4) ----
HEX_NIB:                    ; ASCII -> тетрада в A; CY=1 если не hex
        SUI '0'
        JC HN_BAD
        CPI 10
        JC HN_OK            ; '0'..'9'
        SUI 7
        CPI 16
        JC HN_OK            ; 'A'..'F'
        SUI 20h
        CPI 16
        JC HN_OK            ; 'a'..'f'
HN_BAD:
        STC
        RET
HN_OK:
        ANI 0Fh
        ORA A               ; CY=0
        RET

RX_VAR4:                    ; пропуск не-hex, затем 1..4 hex-цифры -> HL
        LXI D, 0            ; значение
RV4_SKIP:
        CALL RX_BYTE
        CALL HEX_NIB
        JC RV4_SKIP         ; до первой hex-цифры (пробелы, CR, мусор)
RV4_DIG:
        MOV B, A            ; B = цифра
        MOV A, E            ; 16-битный сдвиг (D,E) <<= 4 | цифра
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        PUSH PSW            ; (E_old >> 4)
        MOV A, E
        ANI 0Fh
        RLC
        RLC
        RLC
        RLC                 ; (E_old & 0F) << 4
        ORA B
        MOV E, A
        POP B               ; B = (E_old >> 4)
        MOV A, D
        ANI 0Fh
        RLC
        RLC
        RLC
        RLC                 ; (D_old & 0F) << 4
        ORA B
        MOV D, A
        CALL RX_BYTE
        CALL HEX_NIB
        JNC RV4_DIG         ; следующая цифра
        MOV H, D
        MOV L, E
        RET

RX_WAIT_IDLE:               ; v3.3 (P3): линия в покое (1) >= 2 бит
RWI_H:
        RIM
        ORA A
        JNC RWI_H           ; активность (SID=0) - ждём покой
        MVI D, 2
RWI_L:  MVI E, RXFB
RWI_M:  DCR E
        JNZ RWI_M
        DCR D
        JNZ RWI_L           ; два битных интервала тишины
        RIM
        ORA A
        JNC RWI_H           ; началась новая передача - заново
        RET

; ---- v3.3 (P2): слайс дисплея/клавиатуры с опросом SID ----
; Один вызов = 4 колонки по ~0.5 мс: колонка+сегмент+съём строк KBUF,
; затем цикл опроса SID (~11 мкс): CY=1 - пойман старт-бит RX.
TERM_SLICE:
        MVI A, 0Fh
        OUT DIGP            ; гасим (анти-ghosting)
        MVI C, 0
TS_COL:
        LXI H, DIGTAB
        MOV A, C
        ADD L
        MOV L, A
        MOV A, M
        OUT DIGP            ; колонка C
        LXI H, DIG0
        MOV A, C
        ADD L
        MOV L, A
        MOV A, M            ; глиф DIG[c]
        CMA
        OUT SEGP
        MOV A, C            ; индекс KBUF = 3-c
        MOV E, A
        MVI A, 3
        SUB E
        LXI H, KBUF
        ADD L
        MOV L, A
        IN KBP
        ANI 1Fh
        MOV M, A
        MVI D, 46
TS_LP:
        RIM
        ORA A
        JM TS_OK            ; покой (SID=1)
        STC                 ; SID=0: старт-бит RX
        RET
TS_OK:  DCR D
        JNZ TS_LP
        INR C
        MOV A, C
        CPI 4
        JNZ TS_COL
        MVI A, 0Fh
        OUT DIGP
        ORA A               ; CY=0
        RET

DIGTAB: DB 07h, 0Bh, 0Dh, 0Eh

; ---- вывод HEX ----
TX_NIB:                     ; A -> ASCII младшей тетрады
        ANI 0Fh
        CPI 10
        JNC TXN_HEX
        ADI '0'
        JMP TX_BYTE
TXN_HEX:
        ADI 2Fh             ; '0'+7
        JMP TX_BYTE

TX_HEX2:                    ; A -> "YY"
        PUSH PSW
        RRC
        RRC
        RRC
        RRC
        CALL TX_NIB
        POP PSW
        CALL TX_NIB
        RET

TX_SP:
        MVI A, ' '
        JMP TX_BYTE

TX_CRLF:
        MVI A, 0Dh
        CALL TX_BYTE
        MVI A, 0Ah
        JMP TX_BYTE

TX_ADDR:                    ; HL -> "XXXX: "
        MOV A, H
        CALL TX_HEX2
        MOV A, L
        CALL TX_HEX2
        MVI A, ':'
        CALL TX_BYTE
        JMP TX_SP
        END
