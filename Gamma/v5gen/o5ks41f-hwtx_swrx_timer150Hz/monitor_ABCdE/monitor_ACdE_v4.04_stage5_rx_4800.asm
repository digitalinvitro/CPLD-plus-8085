; =====================================================================
; Монитор ACdE v4.04 для комплекса cpld_8085 (stage_5_rx_4800:
; RST 6.5 по спаду RX (одновибратор CPLD) + аппаратный передатчик UART TX 4800)
; Порты stage_5_rx_4800:
;   OUT 01h (SEGP): сегменты LD1 (D0=a..D6=g, D7=dp, 0 = горит)
;   OUT 02h (DIGP): разряды LD1 (07h=левый[dig3], 0Bh[dig2], 0Dh[dig1], 0Eh=правый[dig0])
;                   Активный разряд dig[i]=0 включает колонку клавиатуры col[i]='1'
;   OUT 04h (KBP) : D7 = SND (зуммер P67)
;   IN  04h (KBP) : D4..D0 = ряды row4..row0 ('1' = нажата), D5 = TXRDY (1 = TX готов)
;   OUT 08h (TXP) : запись байта в аппаратный UART TX 4800 бод 8N1 (линия TX платы)
;   RST 6.5 (0034h): спад RX (старт-бит) -> одновибратор CPLD ~6..7 мкс -> вход в ISR
;   RST 7.5 (003Ch): медленный таймер CPLD (4800/32 ≈ 150 Гц, не используется, замаскирован), RET
;   SID           : RX (программный приём 4800 бод, 8N1, через RIM); SOD не используется
;
; Команды терминала (приём и передача 4800 бод 8N1 через SID и TXP):
;   D [addr [len]]      - дамп памяти по 16 байт в строку с ASCII (по умолчанию 10h байт)
;   E addr bb [cc ...]  - запись байт в ОЗУ начиная с addr
;   G [addr]            - запуск программы (по умолчанию с текущего ADDR)
;   F                   - 16-битный тест ОЗУ словами (8000h..FEFFh)
;   :LLAAAATT...CC      - автозагрузка Intel HEX при вставке в терминал
;   H или ?             - справка по командам
; Эхо командной строки откладывается до CR и передаётся целиком (TXRDY на
; 4800 бод занимает ~2.083 мс на байт; блокирующее эхо внутри приёма сбивало
; бы опрос RX_BYTE и пропускало старт-биты следующих символов).
; =====================================================================

SEGP    EQU 01h             ; Сегменты LD1 (активный 0, унарно A0)
DIGP    EQU 02h             ; Разряды LD1 / колонки клавиатуры (активный 0, унарно A1)
KBP     EQU 04h             ; OUT: D7=SND; IN: D4..D0=ряды, D5=TXRDY (унарно A2)
TXP     EQU 08h             ; Аппаратный UART TX 4800 бод (унарно A3): запись байта
TXRDY   EQU 20h             ; Маска бита D5 в IN KBP (1 = передатчик свободен)

; ---- Тайминги CPU 3.125 МГц (T = 320 нс) ----
RXHB    EQU 19              ; Полбита приёма 4800 бод (~103 мкс)
RXFB    EQU 41              ; Точный интервал бита приёма 4800 бод

; ---- Маски прерываний (SIM) ----
SIM_EN  EQU 0DDh            ; SDE=1, SOD=1, R7.5=1, MSE=1, M7.5=1 (маск.), M6.5=0 (разрешён), M5.5=1
SIM_DIS EQU 0DFh            ; SDE=1, SOD=1, R7.5=1, MSE=1, M7.5=1, M6.5=1, M5.5=1 (все маскированы)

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

; ---- Переменные и буфер строки HEX/команд в верху ОЗУ (FF00h..FFFFh) ----
HEXBUF  EQU 0FF00h          ; Буфер строки команды или Intel HEX (128 байт)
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
CURH    EQU 0FFEDh          ; Текущий адрес строки при разборе HEX (H)
CURL    EQU 0FFEEh          ; Текущий адрес строки при разборе HEX (L)
LBPC    EQU 0FFEFh          ; Счётчик байт в записи HEX
HEX1ST  EQU 0FFF0h          ; Флаг захвата первого адреса данных HEX (0=нет, 1=да)
LSUM    EQU 0FFF1h          ; Контрольная сумма записи HEX
LTY     EQU 0FFF2h          ; Тип записи HEX
TMPH    EQU 0FFF3h          ; Временный регистр H
TMPL    EQU 0FFF4h          ; Временный регистр L
DMPLENH EQU 0FFF5h          ; Счётчик оставшихся байт дампа (H)
DMPLENL EQU 0FFF6h          ; Счётчик оставшихся байт дампа (L)
DMPROW  EQU 0FFF7h          ; Число байт в текущей строке дампа (1..16)
DMPSTRH EQU 0FFF8h          ; Начальный адрес текущей строки дампа (H)
DMPSTRL EQU 0FFF9h          ; Начальный адрес текущей строки дампа (L)
DMPCNT  EQU 0FFFAh          ; Счётчик итераций внутри строки дампа
GOFLAG  EQU 0FFFBh          ; Флаг запуска из UART (1=запустить после выхода из ISR)

; ---- Состояние потокового разбора Intel HEX (FFFC..FFFF) ----
HEXNIB  EQU 0FFFCh          ; Старшая тетрада байта (0FFh = ещё не принята)
HEXMODE EQU 0FFFDh          ; 0=заголовок, 1=данные+КС, 2=запись разобрана
HEXHDR  EQU 0FFFEh          ; Номер байта заголовка (0..3)
HEXCNT  EQU 0FFFFh          ; Осталось байт данных + контрольная сумма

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
        ORG 0034h
        JMP ISR_RST65       ; RST 6.5: спад RX (старт-бит) от одновибратора CPLD
        ORG 0038h
        RET

; ---- Вектор RST 7.5: медленный таймер CPLD ≈150 Гц, замаскирован (M7.5=1), не используется ----
        ORG 003Ch
        RET

; =====================================================================
; Таблицы глифов, раскладки клавиатуры и строк UART
; =====================================================================
        ORG 0044h

GTBL:   DB 3Fh, 06h, 5Bh, 4Fh, 66h, 6Dh, 7Dh, 07h
        DB 7Fh, 6Fh, 77h, 7Ch, 39h, 5Eh, 79h, 71h

KEYTBL: DB 0Ah, 0Bh, 0Ch, 0Dh   ; row0: A  B  C  D (col0..col3)
        DB 07h, 08h, 09h, 0Eh   ; row1: 7  8  9  E
        DB 04h, 05h, 06h, 0Fh   ; row2: 4  5  6  F
        DB 01h, 02h, 03h, 10h   ; row3: 1  2  3  Enter (10h)
        DB 00h, 11h, 12h, 0FFh  ; row4: 0  F1 (11h)  F2 (12h)  --

RAMPAT: DB 00h, 00h             ; Слово 0000h
        DB 0FFh, 0FFh           ; Слово FFFFh
        DB 0AAh, 55h            ; Слово 55AAh
        DB 55h, 0AAh            ; Слово AA55h

TXBAN:  DB 0Dh, 0Ah, 'ACdE v4.04 (stage_5_rx_4800)', 0Dh, 0Ah, '>', 00h
TXOK:   DB 0Dh, 0Ah, 'OK', 0Dh, 0Ah, '>', 00h
TXERR:  DB 0Dh, 0Ah, 'ERR', 0Dh, 0Ah, '>', 00h
TXCRLF: DB 0Dh, 0Ah, 00h
TXHELP: DB 'Cmd: D [addr [len]] / E addr bb.. / G [addr] / F / :HEX', 0Dh, 0Ah, 00h

; =====================================================================
; Старт монитора
; =====================================================================
        ORG 0100h

START:
        DI
        LXI SP, SP0
        MVI A, 0Fh
        OUT DIGP            ; Гасим индикатор и все колонки клавиатуры
        XRA A
        OUT KBP             ; Выключаем зуммер (D7=0)
        STA ADDRL
        STA GOFLAG
        STA HEX1ST          ; Сброс флага захвата адреса Intel HEX
        MVI A, 80h          ; Стартовый рабочий адрес = 8000h
        STA ADDRH
        MVI A, K_NONE
        STA LASTKEY

        MVI A, SIM_DIS      ; Маскируем RST6.5 (и RST7.5) на время инициализации
        SIM
        CALL BEEP_OK        ; Короткий приветственный сигнал
        LXI H, TXBAN
        CALL TX_STR         ; Отправляем баннер в терминал (аппаратный TX 4800)
        CALL ENTER_MENU     ; Переходим в меню "ACdE"

        MVI A, SIM_EN       ; Разрешаем RST 6.5 (M6.5=0); RST 7.5 остаётся замаскирован
        SIM
        EI                  ; Разрешаем прерывания для приёма команд с терминала

; =====================================================================
; Главный цикл монитора
; =====================================================================
MAIN_LOOP:
        CALL REFRESH_DISP   ; Регенерация 4 разрядов LD1
        CALL SCAN_KEY       ; Опрос матрицы 5x4 через DIGP
        CPI K_NONE
        JZ MAIN_LOOP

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
        CPI 0Bh             ; 'b' -> Ручной загрузчик Intel HEX (4800 бод)
        JZ GO_HEXLOAD
        CPI 0Fh             ; 'F' -> Встроенный 16-битный RAM-тест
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

; ---- 6. Выполнение программы пользователя (E = GO или G из терминала) ----
GO_EXEC:
        DI
        MVI A, SIM_DIS      ; Маскируем RST6.5 на время работы программы пользователя
        SIM
        MVI A, 0Fh
        OUT DIGP            ; Гасим индикатор и колонки
        XRA A
        OUT KBP             ; Выключаем зуммер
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
        MVI A, SIM_DIS
        SIM
        CALL BEEP_OK
        CALL ENTER_MENU
        LXI H, TXOK
        CALL TX_STR
        MVI A, SIM_EN       ; Снова разрешаем RST 6.5 (команды с терминала)
        SIM
        EI
        JMP MAIN_LOOP

; =====================================================================
; 7. Обработчик прерывания RST 6.5 (спад RX: команды терминала и авто-HEX по ':')
;    Вход по одному импульсу CPLD на спад старт-бита RX. На время всего ISR
;    прерывания запрещены (IE=0), поэтому импульсы от битов данных той же
;    посылки игнорируются — повторного входа нет, байты принимаются опросом SID.
; =====================================================================
ISR_RST65:
        PUSH PSW
        PUSH B
        PUSH D
        PUSH H

        MVI A, 0Fh
        OUT DIGP            ; Гасим индикатор на время приёма по UART

        ; Первый байт уже начал передаваться (спад старт-бита вызвал RST 6.5)
        CALL RX_FIRST_BYTE
        CPI ':'             ; Начало Intel HEX?
        JZ ISR_AUTO_HEX

        CPI 0Dh             ; Пустой Enter?
        JZ ISR_PROMPT_ONLY
        CPI 0Ah
        JZ ISR_DONE

        ; Сохраняем первый символ команды. Эхо всей строки откладываем до CR:
        ; на 4800 бод ожидание TXRDY (2.083 мс на байт) внутри цикла приёма
        ; сдвигает опрос RX_BYTE и приводит к пропуску старт-битов.
        LXI H, HEXBUF
        MOV M, A
        INX H

ISR_CMD_LOOP:
        CALL RX_BYTE
        CPI 0Dh             ; Enter (CR) завершает ввод команды
        JZ ISR_CMD_END
        CPI 0Ah             ; Игнорируем LF
        JZ ISR_CMD_LOOP
        CPI 08h             ; Backspace (BS)
        JZ ISR_BS
        CPI 7Fh             ; Delete (DEL)
        JZ ISR_BS
        MOV M, A
        INX H
        MOV A, L
        CPI 7Eh
        JNZ ISR_CMD_LOOP
        JMP ISR_CMD_END

ISR_BS:
        MOV A, L
        ORA A
        JZ ISR_CMD_LOOP
        DCX H               ; Стирание в буфере; эхо строки будет при CR
        JMP ISR_CMD_LOOP

ISR_CMD_END:
        MVI M, 00h
        ; Эхо принятой строки целиком (после освобождения линии приёма)
        LXI H, HEXBUF
        CALL TX_STR
        LXI H, TXCRLF
        CALL TX_STR
        CALL PARSE_TERM_CMD
        JMP ISR_CHECK_GO

ISR_PROMPT_ONLY:
        LXI H, TXCRLF
        CALL TX_STR
        MVI A, '>'
        CALL TX_BYTE
        JMP ISR_DONE

ISR_AUTO_HEX:
        ; Переходим в потоковый приём Intel HEX (без эха, первый ':' уже принят)
        CALL HEX_STREAM_BODY
        JMP ISR_DONE

ISR_CHECK_GO:
        LDA GOFLAG
        ORA A
        JZ ISR_DONE
        XRA A
        STA GOFLAG
        ; Сбрасываем стек прерывания и переходим в GO_EXEC
        POP H
        POP D
        POP B
        POP PSW
        POP H               ; Убираем адрес возврата из прерывания
        JMP GO_EXEC

ISR_DONE:
        MVI A, SIM_EN       ; Разрешаем RST 6.5 (M6.5=0); RST 7.5 замаскирован
        SIM
        POP H
        POP D
        POP B
        POP PSW
        EI
        RET

; =====================================================================
; Парсер команд терминала из HEXBUF
; =====================================================================
PARSE_TERM_CMD:
        LXI H, HEXBUF
        CALL SKIP_SPACES
        MOV A, M
        ORA A
        RZ

        CALL TO_UPPER
        INX H               ; HL указывает на аргументы после буквы команды

        CPI 'D'
        JZ CMD_DUMP
        CPI 'E'
        JZ CMD_EDIT
        CPI 'G'
        JZ CMD_GO
        CPI 'F'
        JZ CMD_RAMTEST
        CPI 'H'
        JZ CMD_HELP
        CPI '?'
        JZ CMD_HELP

        LXI H, TXERR
        CALL TX_STR
        RET

CMD_HELP:
        LXI H, TXHELP
        CALL TX_STR
        MVI A, '>'
        CALL TX_BYTE
        RET

; ---- Команда D [addr [len]]: дамп по 16 байт в строку + ASCII ----
CMD_DUMP:
        CALL SKIP_SPACES
        MOV A, M
        ORA A
        JZ CMD_DUMP_DEF     ; Без аргументов -> 16 байт с текущего ADDR

        CALL PARSE_HEX16    ; DE = начальный адрес
        JC CMD_DUMP_ERR
        MOV A, E
        STA ADDRL
        MOV A, D
        STA ADDRH

        CALL SKIP_SPACES
        MOV A, M
        ORA A
        JZ CMD_DUMP_DEF     ; Указан только адрес -> длина 16 байт (0010h)

        CALL PARSE_HEX16    ; DE = длина дампа
        JC CMD_DUMP_ERR
        MOV A, D
        ORA E
        JZ CMD_DUMP_ERR     ; Нулевая длина недопустима
        MOV A, E
        STA DMPLENL
        MOV A, D
        STA DMPLENH
        JMP CMD_DUMP_START

CMD_DUMP_DEF:
        MVI A, 10h
        STA DMPLENL
        XRA A
        STA DMPLENH

CMD_DUMP_START:
        LDA ADDRL
        MOV L, A
        LDA ADDRH
        MOV H, A            ; HL = текущий адрес дампа

DMP_LINE_LOOP:
        ; Проверяем, остались ли ещё байты (DMPLENH:DMPLENL != 0)
        LDA DMPLENH
        MOV B, A
        LDA DMPLENL
        ORA B
        JZ DMP_ALL_DONE

        ; Сохраняем начальный адрес текущей строки для ASCII-колонки
        MOV A, L
        STA DMPSTRL
        MOV A, H
        STA DMPSTRH

        ; Вычисляем DMPROW = min(16, DMPLENH:DMPLENL)
        LDA DMPLENH
        ORA A
        JNZ DMP_ROW_16
        LDA DMPLENL
        CPI 10h
        JNC DMP_ROW_16
        STA DMPROW
        JMP DMP_PRINT_ADDR

DMP_ROW_16:
        MVI A, 10h
        STA DMPROW

DMP_PRINT_ADDR:
        ; Печатаем адрес строки "AAAA: "
        MOV A, H
        CALL TX_HEX8
        MOV A, L
        CALL TX_HEX8
        MVI A, ':'
        CALL TX_BYTE
        MVI A, ' '
        CALL TX_BYTE

        ; Печатаем DMPROW байт в HEX (TX_BYTE сохраняет регистры; счётчики в памяти)
        LDA DMPROW
        STA DMPCNT

DMP_HEX_LOOP:
        MOV A, M
        INX H
        PUSH H              ; Сохраняем текущий указатель HL в ОЗУ
        CALL TX_HEX8
        MVI A, ' '
        CALL TX_BYTE
        POP H               ; Восстанавливаем HL

        LDA DMPCNT
        DCR A
        STA DMPCNT
        JNZ DMP_HEX_LOOP

        ; Сохраняем продвинутый адрес HL в ADDRH:ADDRL
        MOV A, L
        STA ADDRL
        MOV A, H
        STA ADDRH

        ; Добиваем пробелами до 16 столбцов, если строка неполная (DMPROW < 16)
        LDA DMPROW
        MOV B, A
        MVI A, 10h
        SUB B
        JZ DMP_ASCII_SEP
        STA DMPCNT
DMP_PAD_LOOP:
        MVI A, ' '
        CALL TX_BYTE
        MVI A, ' '
        CALL TX_BYTE
        MVI A, ' '
        CALL TX_BYTE
        LDA DMPCNT
        DCR A
        STA DMPCNT
        JNZ DMP_PAD_LOOP

DMP_ASCII_SEP:
        MVI A, '|'
        CALL TX_BYTE
        MVI A, ' '
        CALL TX_BYTE

        ; Печатаем ASCII-представление с начального адреса строки DMPSTRH:DMPSTRL
        LDA DMPSTRL
        MOV L, A
        LDA DMPSTRH
        MOV H, A
        LDA DMPROW
        STA DMPCNT

DMP_ASC_LOOP:
        MOV A, M
        INX H
        PUSH H
        CPI 20h
        JC DMP_ASC_DOT
        CPI 7Fh
        JNC DMP_ASC_DOT
        JMP DMP_ASC_OUT
DMP_ASC_DOT:
        MVI A, '.'
DMP_ASC_OUT:
        CALL TX_BYTE
        POP H

        LDA DMPCNT
        DCR A
        STA DMPCNT
        JNZ DMP_ASC_LOOP

        ; Перевод строки CRLF
        LXI H, TXCRLF
        CALL TX_STR

        ; Уменьшаем общий счётчик DMPLENH:DMPLENL на DMPROW (1..16)
        LDA DMPROW
        MOV B, A
        LDA DMPLENL
        SUB B
        STA DMPLENL
        JNC DMP_NO_BORROW
        LDA DMPLENH
        DCR A
        STA DMPLENH
DMP_NO_BORROW:
        ; Восстанавливаем продвинутый адрес HL для следующей строки
        LDA ADDRL
        MOV L, A
        LDA ADDRH
        MOV H, A
        JMP DMP_LINE_LOOP

DMP_ALL_DONE:
        CALL SHOW_ADDR_DIGS
        MVI A, ST_SHOW
        STA STATE
        MVI A, '>'
        CALL TX_BYTE
        RET

CMD_DUMP_ERR:
        LXI H, TXERR
        CALL TX_STR
        RET

; ---- Команда E addr bb [cc ...]: запись байт в ОЗУ ----
CMD_EDIT:
        CALL SKIP_SPACES
        CALL PARSE_HEX16    ; DE = начальный адрес записи
        JC CMD_EDIT_ERR
        MOV A, E
        STA ADDRL
        MOV A, D
        STA ADDRH
        MVI C, 00h          ; Счётчик записанных байт

CMD_EDIT_LOOP:
        CALL SKIP_SPACES
        MOV A, M
        ORA A
        JZ CMD_EDIT_DONE
        CALL PARSE_HEX8     ; B = очередной байт
        JC CMD_EDIT_ERR
        MOV A, B
        STAX D
        LDAX D
        CMP B
        JNZ CMD_EDIT_ERR    ; Ошибка записи (ПЗУ или неисправное ОЗУ)
        INX D
        INR C
        JMP CMD_EDIT_LOOP

CMD_EDIT_DONE:
        MOV A, C
        ORA A
        JZ CMD_EDIT_ERR     ; Не указано ни одного байта
        CALL SHOW_ADDR_DIGS
        MVI A, ST_SHOW
        STA STATE
        LXI H, TXOK
        CALL TX_STR
        RET

CMD_EDIT_ERR:
        LXI H, TXERR
        CALL TX_STR
        RET

; ---- Команда G [addr]: запуск программы ----
CMD_GO:
        CALL SKIP_SPACES
        MOV A, M
        ORA A
        JZ CMD_GO_SET
        CALL PARSE_HEX16
        JC CMD_EDIT_ERR
        MOV A, E
        STA ADDRL
        MOV A, D
        STA ADDRH
CMD_GO_SET:
        MVI A, 01h
        STA GOFLAG
        RET

; ---- Команда F: тест ОЗУ словами из терминала ----
CMD_RAMTEST:
        CALL RUN_RAMTEST_CORE
        JNZ CMD_RT_FAIL
        LXI H, TXOK
        CALL TX_STR
        RET
CMD_RT_FAIL:
        LXI H, TXERR
        CALL TX_STR
        RET

; ---------------------------------------------------------------------
; Вспомогательные функции парсера и вывода HEX в терминал
; ---------------------------------------------------------------------
SKIP_SPACES:
        MOV A, M
        CPI ' '
        RNZ
        INX H
        JMP SKIP_SPACES

TO_UPPER:
        CPI 'a'
        RC
        CPI 'z'+1
        RNC
        SUI 20h
        RET

; Разбор до 4 HEX-цифр по указателю HL -> результат в DE, CY=1 при ошибке
PARSE_HEX16:
        LXI D, 0000h
        MVI C, 00h
PH16_LP:
        MOV A, M
        CALL CHECK_HEX_CHAR
        JC PH16_END
        INX H
        INR C
        MOV B, A
        ; Сдвиг DE влево на 4 бита через XCHG
        XCHG
        DAD H
        DAD H
        DAD H
        DAD H
        MOV A, L
        ORA B
        MOV L, A
        XCHG
        JMP PH16_LP
PH16_END:
        MOV A, C
        ORA A
        JZ PH16_ERR
        CPI 05h
        JNC PH16_ERR
        ORA A               ; CY = 0
        RET
PH16_ERR:
        STC
        RET

; Разбор 2 HEX-цифр по указателю HL -> результат в B, CY=1 при ошибке
PARSE_HEX8:
        MOV A, M
        CALL CHECK_HEX_CHAR
        RC
        INX H
        RLC
        RLC
        RLC
        RLC
        ANI 0F0h
        MOV B, A
        MOV A, M
        CALL CHECK_HEX_CHAR
        RC
        INX H
        ORA B
        MOV B, A
        ORA A               ; CY = 0
        RET

; Проверка HEX-символа в A: если валиден -> A=0..15, CY=0; иначе CY=1
CHECK_HEX_CHAR:
        CALL TO_UPPER
        CPI '0'
        RC
        CPI '9'+1
        JC CHC_DIG
        CPI 'A'
        RC
        CPI 'F'+1
        JNC CHC_BAD
        SUI 'A'-10
        ORA A
        RET
CHC_DIG:
        SUI '0'
        ORA A
        RET
CHC_BAD:
        STC
        RET

; Вывод байта A в виде двух HEX-символов в терминал
TX_HEX8:
        PUSH PSW
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL NIB_TO_ASCII
        CALL TX_BYTE
        POP PSW
        ANI 0Fh
        CALL NIB_TO_ASCII
        CALL TX_BYTE
        RET

NIB_TO_ASCII:
        CPI 10
        JC NTA_DIG
        ADI 'A'-10
        RET
NTA_DIG:
        ADI '0'
        RET

; =====================================================================
; 8. Загрузчик Intel HEX (кнопка 'b' ИЛИ автоматический приём по ':')
;    Автоматически заносит адрес первой записи данных в ADDRH:ADDRL
; =====================================================================
GO_HEXLOAD:
        DI
        MVI A, SIM_DIS      ; На время ручной загрузки маскируем RST 6.5
        SIM
        MVI A, 0Fh
        OUT DIGP            ; Гасим индикатор на время приёма HEX
        XRA A
        STA HEX1ST          ; Сбрасываем флаг захвата стартового адреса
        MVI A, '>'          ; Сигнал готовности в терминал ПК
        CALL TX_BYTE
        CALL HEX_WAIT_COLON ; Ждём ':' -> HEX_STREAM_BODY (RET по концу/ошибке потока)
        MVI A, SIM_EN       ; После загрузки снова разрешаем RST 6.5
        SIM
        EI
        JMP MAIN_LOOP

HEX_WAIT_COLON:
        CALL RX_BYTE
        CPI ':'
        JNZ HEX_WAIT_COLON

HEX_STREAM_BODY:
        ; Если вошли из прерывания RST 6.5, сбрасываем HEX1ST перед первой строкой
        LDA HEX1ST
        CPI 01h
        JZ HEX_RCV_START
        XRA A
        STA HEX1ST

HEX_RCV_START:
        LXI H, HEXBUF
        MVI A, 0FFh
        STA HEXNIB
        XRA A
        STA HEXMODE         ; 0 = приём заголовка записи
        STA HEXHDR
        STA LSUM
HEX_RCV_LINE:
        CALL RX_BYTE
        CPI 0Dh
        JZ HEX_LINE_END
        CPI 0Ah
        JZ HEX_LINE_END
        MOV M, A
        INX H
        CALL HEX_FEED_CHAR  ; разбор байта на лету, во время приёма строки
        MOV A, L
        CPI 7Fh
        JNZ HEX_RCV_LINE
        JMP HEX_LINE_END

HEX_LINE_END:
        MVI M, 00h
        LDA HEXMODE
        CPI 02h
        JNZ HEX_ERR         ; строка оборвана до контрольной суммы
        LDA LSUM
        ORA A
        JNZ HEX_ERR

        MVI A, '.'
        CALL TX_BYTE

        LDA LTY
        CPI 01h
        JNZ HEX_WAIT_COLON

        XRA A
        STA HEX1ST          ; Сбрасываем флаг для следующей загрузки
        CALL SHOW_ADDR_DIGS
        MVI A, ST_SHOW
        STA STATE
        LXI H, TXOK
        CALL TX_STR
        CALL BEEP_OK
        RET                 ; RST6.5/EI разрешает вызывающая сторона (ISR_DONE или GO_HEXLOAD)

; ---------------------------------------------------------------------
; Потоковый разбор Intel HEX.
; Строка разбирается по мере приёма символов, поэтому после CR/LF остаётся
; только проверить контрольную сумму и вывести '.' — монитор успевает
; синхронизироваться со следующей строкой даже без паузы (CRLF/CR/LF подряд).
; ---------------------------------------------------------------------
HEX_FEED_CHAR:
        ; A = ASCII-символ после ведущего ':', HL = указатель в HEXBUF
        PUSH H
        CALL ASCII_TO_NIB
        MOV C, A
        LDA HEXMODE
        CPI 02h
        JZ HFC_DONE         ; хвост после контрольной суммы игнорируем
        LDA HEXNIB
        CPI 0FFh
        JNZ HFC_LOW
        MOV A, C
        STA HEXNIB
        JMP HFC_DONE
HFC_LOW:
        RLC
        RLC
        RLC
        RLC
        ORA C
        MOV B, A            ; собранный байт
        MVI A, 0FFh
        STA HEXNIB
        MOV A, B
        CALL HEX_PUT_BYTE
HFC_DONE:
        POP H
        RET

HEX_PUT_BYTE:
        ; A = очередной байт записи (заголовок / данные / контрольная сумма)
        MOV B, A
        LDA HEXMODE
        CPI 01h
        JZ HPB_MODE1
        CPI 02h
        RZ
        ; --- заголовок: 4 байта LL, AAH, AAL, TT ---
        LDA LSUM
        ADD B
        STA LSUM
        LDA HEXHDR
        CPI 00h
        JZ HPB_H0
        CPI 01h
        JZ HPB_H1
        CPI 02h
        JZ HPB_H2
        MOV A, B
        STA LTY
        ; первая запись данных задаёт ADDRH:ADDRL
        LDA LTY
        ORA A
        JNZ HPB_HDR_DONE
        LDA LBPC
        ORA A
        JZ HPB_HDR_DONE
        LDA HEX1ST
        ORA A
        JNZ HPB_HDR_DONE
        LDA CURL
        STA ADDRL
        LDA CURH
        STA ADDRH
        MVI A, 01h
        STA HEX1ST
HPB_HDR_DONE:
        LDA LBPC
        INR A               ; байты данных + контрольная сумма
        STA HEXCNT
        MVI A, 01h
        STA HEXMODE
        RET
HPB_H0:
        MOV A, B
        STA LBPC
        JMP HPB_HDR_NEXT
HPB_H1:
        MOV A, B
        STA CURH
        JMP HPB_HDR_NEXT
HPB_H2:
        MOV A, B
        STA CURL
HPB_HDR_NEXT:
        LDA HEXHDR
        INR A
        STA HEXHDR
        RET

HPB_MODE1:
        LDA HEXCNT
        CPI 01h
        JZ HPB_CHK          ; последний байт — контрольная сумма
        DCR A
        STA HEXCNT
        ; запись байта данных по CURH:CURL с инкрементом указателя
        LDA CURL
        MOV L, A
        LDA CURH
        MOV H, A
        MOV M, B
        INX H
        MOV A, H
        STA CURH
        MOV A, L
        STA CURL
        LDA LSUM
        ADD B
        STA LSUM
        RET
HPB_CHK:
        LDA LSUM
        ADD B
        STA LSUM
        XRA A
        STA HEXCNT
        MVI A, 02h
        STA HEXMODE
        RET

HEX_ERR:
        XRA A
        STA HEX1ST
        MVI A, 0Dh
        CALL TX_BYTE
        MVI A, 0Ah
        CALL TX_BYTE
        LXI H, HEXBUF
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
        RET                 ; RST6.5/EI разрешает вызывающая сторона (ISR_DONE или GO_HEXLOAD)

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

; ---- Приём первого байта после срабатывания прерывания RST 6.5 (спад RX) ----
RX_FIRST_BYTE:
        MVI D, RXHB
RXF_H:  DCR D
        JNZ RXF_H

        MVI C, 8
        MVI E, 00h
RXF_B:  MVI D, RXFB
RXF_F:  DCR D
        JNZ RXF_F

        RIM
        ANI 80h
        MOV B, A
        MOV A, E
        ORA A
        RAR
        ORA B
        MOV E, A
        DCR C
        JNZ RXF_B

        MVI D, RXHB
RXF_S:  DCR D
        JNZ RXF_S
        MOV A, E
        RET

; ---- Обычный приём байта по SID ----
RX_BYTE:
        RIM
        ORA A
        JM RX_BYTE

        MVI D, RXHB
RX_HLP: DCR D
        JNZ RX_HLP

        RIM
        ORA A
        JM RX_BYTE

        MVI C, 8
        MVI E, 00h
RX_BLP: MVI D, RXFB
RX_FLP: DCR D
        JNZ RX_FLP

        RIM
        ANI 80h
        MOV B, A
        MOV A, E
        ORA A
        RAR
        ORA B
        MOV E, A
        DCR C
        JNZ RX_BLP

        MVI D, RXHB
RX_SLP: DCR D
        JNZ RX_SLP
        MOV A, E
        RET

TX_STR:
        MOV A, M
        ORA A
        RZ
        CALL TX_BYTE
        INX H
        JMP TX_STR

; ---- Передача байта через аппаратный UART TX 4800 (OUT 08h) ----
; Байт выдаётся только после готовности передатчика: IN 04h, D5=1 (TXRDY).
; Готовность поднимается после полного стоп-бита (10 бит 8N1).
; Сохраняет ВСЕ регистры и флаги (A, B, C, D, E, H, L, PSW).
TX_BYTE:
        PUSH PSW            ; Сохраняем A и флаги
        PUSH B
        PUSH D
        PUSH H
        MOV  E, A           ; E = передаваемый байт (восстановится из стека)
TX_WAIT:
        IN   KBP            ; D5 = TXRDY (1 = передатчик свободен)
        ANI  TXRDY
        JZ   TX_WAIT
        MOV  A, E
        OUT  TXP            ; Запуск аппаратной передачи 8N1 4800
        POP  H
        POP  D
        POP  B
        POP  PSW
        RET

; =====================================================================
; 9. Встроенный 16-битный RAM-тест ОЗУ словами (8000h..FEFFh)
; =====================================================================
GO_RAMTEST:
        DI
        MVI A, SIM_DIS
        SIM
        CALL RUN_RAMTEST_CORE
        MVI A, SIM_EN
        SIM
        EI
        JMP MAIN_LOOP

RUN_RAMTEST_CORE:
        MVI A, 0Fh
        OUT DIGP

        LXI D, RAMPAT
        MVI C, 4

RT_PAT_LOOP:
        LDAX D
        STA TMPL
        INX D
        LDAX D
        STA TMPH
        INX D
        PUSH D
        PUSH B

        LXI H, 8000h
RT_WR_WORD:
        LDA TMPL
        MOV M, A
        INX H
        LDA TMPH
        MOV M, A
        INX H
        MOV A, H
        CPI 0FFh
        JNZ RT_WR_WORD

        LXI H, 8000h
RT_RD_WORD:
        LDA TMPL
        CMP M
        JNZ RT_FAIL_POP
        INX H
        LDA TMPH
        CMP M
        JNZ RT_FAIL_DCX_POP
        INX H
        MOV A, H
        CPI 0FFh
        JNZ RT_RD_WORD

        POP B
        POP D
        DCR C
        JNZ RT_PAT_LOOP

        LXI H, 8000h
RT_WR_ADDR:
        MOV M, L
        INX H
        MOV M, H
        INX H
        MOV A, H
        CPI 0FFh
        JNZ RT_WR_ADDR

        LXI H, 8000h
RT_RD_ADDR:
        MOV A, M
        CMP L
        JNZ RT_FAIL_NOPOP
        INX H
        MOV A, M
        CMP H
        JNZ RT_FAIL_DCX_NOPOP
        INX H
        MOV A, H
        CPI 0FFh
        JNZ RT_RD_ADDR

        ; ---- Фаза 3: побайтный walking-bit (01h,02h,04h..80h) ----
        ; каждая единичная "1" идёт по всем 8 битам каждого байта области:
        ; ловит подзалипшие линии данных на байтовом уровне (фазы 1-2 работают
        ; 16-битными словами и одиночный залипший бит могут маскировать).
        MVI B, 01h          ; текущий битовый шаблон
RT_WB_PAT:
        LXI H, 8000h
RT_WB_WR:
        MOV M, B
        INX H
        MOV A, H
        CPI 0FFh
        JNZ RT_WB_WR

        LXI H, 8000h
RT_WB_RD:
        MOV A, M
        CMP B
        JNZ RT_FAIL_COMMON  ; сбой: HL = адрес байта (стек не занят)
        INX H
        MOV A, H
        CPI 0FFh
        JNZ RT_WB_RD

        MOV A, B
        RLC                 ; 01h -> 02h -> ... -> 80h -> 01h
        MOV B, A
        CPI 01h
        JNZ RT_WB_PAT

        ; ---- Фаза 4: слово-счётчик (в каждое слово - его номер) ----
        ; младшие байты слов пробегают все коды 00h..FFh подряд (запись
        ; инкрементом), проверка тем же счётчиком: ловит зависание содержимого
        ; от адреса и межбайтные переходы при инкременте через 0FFh/0000h.
        LXI B, 0000h        ; BC = счётчик слов
        LXI H, 8000h
RT_WC_WR:
        MOV M, C
        INX H
        MOV M, B
        INX H
        INX B
        MOV A, H
        CPI 0FFh
        JNZ RT_WC_WR

        LXI B, 0000h
        LXI H, 8000h
RT_WC_RD:
        MOV A, M
        CMP C               ; младший байт счётчика
        JNZ RT_WC_FAIL
        INX H
        MOV A, M
        CMP B               ; старший байт счётчика
        JNZ RT_WC_FAIL1
        INX H
        INX B
        MOV A, H
        CPI 0FFh
        JNZ RT_WC_RD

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
        XRA A               ; Z = 1 (успех)
        RET

RT_FAIL_DCX_POP:
        DCX H
RT_FAIL_POP:
        POP B
        POP D
        JMP RT_FAIL_COMMON

RT_FAIL_DCX_NOPOP:
        DCX H
RT_FAIL_NOPOP:
RT_WC_FAIL1:
        DCX H               ; сбой старшего байта слова: адрес младшего
RT_WC_FAIL:
RT_FAIL_COMMON:
        MOV A, L
        STA ADDRL
        MOV A, H
        STA ADDRH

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
        MVI A, 01h
        ORA A               ; Z = 0 (ошибка)
        RET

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
        MVI A, 0Fh
        OUT DIGP
        LDA DIG0
        CMA
        OUT SEGP
        MVI A, 07h          ; Крайний левый разряд (dig[3]=0)
        OUT DIGP
        CALL DLY_1MS

        MVI A, 0Fh
        OUT DIGP
        LDA DIG1
        CMA
        OUT SEGP
        MVI A, 0Bh          ; 2-й разряд слева (dig[2]=0)
        OUT DIGP
        CALL DLY_1MS

        MVI A, 0Fh
        OUT DIGP
        LDA DIG2
        CMA
        OUT SEGP
        MVI A, 0Dh          ; 3-й разряд слева (dig[1]=0)
        OUT DIGP
        CALL DLY_1MS

        MVI A, 0Fh
        OUT DIGP
        LDA DIG3
        CMA
        OUT SEGP
        MVI A, 0Eh          ; Крайний правый разряд (dig[0]=0)
        OUT DIGP
        CALL DLY_1MS

        MVI A, 0Fh
        OUT DIGP
        RET

DLY_1MS:
        MVI A, 80h
D1M_L:  DCR A
        JNZ D1M_L
        RET

; ---------------------------------------------------------------------
; Опрос матрицы 5x4 (stage_5_rx: колонки col0..col3 совмещены с dig0..dig3)
; ---------------------------------------------------------------------
SCAN_KEY:
        MVI A, 0FFh
        OUT SEGP
        MVI B, 0Eh          ; 1110b -> dig[0]=0 -> col0='1'
        MVI C, 00h

SK_COL: MOV A, B
        OUT DIGP
        NOP
        IN  KBP
        ANI 1Fh
        JNZ SK_HIT

        INR C
        MOV A, C
        CPI 04h
        JZ SK_NONE

        MOV A, B
        RLC
        ORI 01h
        ANI 0Fh
        MOV B, A
        JMP SK_COL

SK_NONE:
        MVI A, 0Fh
        OUT DIGP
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
        MVI A, 0Fh
        OUT DIGP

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

; ---------------------------------------------------------------------
; Управление звуком (порт 04h, бит D7)
; ---------------------------------------------------------------------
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
END
