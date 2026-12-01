;=====================================================================
; Полный стресс-тест 32 КБ ОЗУ (8000h..FFFFh) и арбитра CPLD
; Этап 1 (11--): Уникальный адрес в каждой ячейке (проверка A0..A14)
; Этап 2 (22--): Сплошной инверсный проход 55h / AAh (вверх и вниз)
; Этап 3 (33--): Бегущая '1' и бегущий '0' по всем 8 битам шины данных
; Этап 4 (44--): Выполнение подпрограммы процессором прямо из ОЗУ (9000h)
; Норма: после прохода круга показывает [Номер круга 01..FF] [--]
; Ошибка: раз в секунду меняет на экране [Адрес сбоя] <-> [Зап/Счит]
;=====================================================================

        ORG 0000h

START:
        LXI SP, 0FFF0h      ; Стек вверху ОЗУ (оставляем 16 байт под переменные)
        MVI A, 0Fh
        OUT 02h             ; Гасим дисплей

        ; Переменные теста в самом верху ОЗУ (FFF8h..FFFFh):
        ; FFF8h = счётчик пройденных кругов (PASS_CNT)
        ; FFF9h = номер текущего этапа (11h, 22h, 33h, 44h)
        XRA A
        STA 0FFF8h          ; PASS_CNT = 0

MAIN_CYCLE:
        ;=============================================================
        ; ЭТАП 1 (11--): Проверка всех адресных линий A0..A14
        ; Записываем (H ^ L) во все 32 КБ, затем проверяем отдельным проходом
        ;=============================================================
        MVI A, 11h
        STA 0FFF9h
        CALL SHOW_STAGE_BRIEF

        LXI H, 8000h
ST1_FILL:
        MOV A, H
        XRA L               ; Уникальный контрольный байт = H XOR L
        MOV M, A            ; DMA-запись в ОЗУ
        INX H
        MOV A, H
        CPI 0FFh            ; Не затираем служебные ячейки FFF0h..FFFFh!
        JNZ ST1_FILL
        MOV A, L
        CPI 0F0h
        JNZ ST1_FILL

        ; Второй проход: чтение и сверка уникальности адресов
        LXI H, 8000h
ST1_CHECK:
        MOV A, H
        XRA L
        MOV B, A            ; B = ожидаемое значение
        MOV C, M            ; C = реально считанное из ОЗУ
        MOV A, C
        CMP B
        JNZ FAIL_REPORT     ; Если A0..A14 залипла — сразу поймаем здесь!
        INX H
        MOV A, H
        CPI 0FFh
        JNZ ST1_CHECK
        MOV A, L
        CPI 0F0h
        JNZ ST1_CHECK

        ;=============================================================
        ; ЭТАП 2 (22--): Сплошной March-тест (55h вверх, AAh вниз)
        ;=============================================================
        MVI A, 22h
        STA 0FFF9h
        CALL SHOW_STAGE_BRIEF

        ; Заливаем 55h снизу вверх (8000h -> FFEFh)
        LXI H, 8000h
ST2_FILL55:
        MVI M, 55h
        INX H
        MOV A, H
        CPI 0FFh
        JNZ ST2_FILL55
        MOV A, L
        CPI 0F0h
        JNZ ST2_FILL55

        ; Проверяем 55h и сразу перезаписываем AAh сверху вниз (FFEFh -> 8000h)
        LXI H, 0FFEFh
ST2_MARCH_DN:
        MVI B, 55h
        MOV C, M
        MOV A, C
        CMP B
        JNZ FAIL_REPORT

        MVI M, 0AAh         ; Пишем инверсию AAh
        INX H               ; Быстрая проверка границ: идём вниз через DCX H
        DCX H
        DCX H
        MOV A, H
        CPI 7Fh             ; Дошли ниже 8000h (7FFFh)?
        JNZ ST2_MARCH_DN

        ; Проверяем AAh снизу вверх (8000h -> FFEFh)
        LXI H, 8000h
ST2_CHK_AA:
        MVI B, 0AAh
        MOV C, M
        MOV A, C
        CMP B
        JNZ FAIL_REPORT
        INX H
        MOV A, H
        CPI 0FFh
        JNZ ST2_CHK_AA
        MOV A, L
        CPI 0F0h
        JNZ ST2_CHK_AA

        ;=============================================================
        ; ЭТАП 3 (33--): Бегущая '1' и бегущий '0' по шине данных
        ;=============================================================
        MVI A, 33h
        STA 0FFF9h
        CALL SHOW_STAGE_BRIEF

        LXI H, 8000h
ST3_LOOP:
        MVI B, 01h          ; Бегущая '1': 01, 02, 04, 08, 10, 20, 40, 80
ST3_BIT1:
        MOV M, B
        MOV C, M
        MOV A, C
        CMP B
        JNZ FAIL_REPORT
        MOV A, B
        RLC
        MOV B, A
        CPI 01h
        JNZ ST3_BIT1

        MVI B, 0FEh         ; Бегущий '0': FE, FD, FB, F7, EF, DF, BF, 7F
ST3_BIT0:
        MOV M, B
        MOV C, M
        MOV A, C
        CMP B
        JNZ FAIL_REPORT
        MOV A, B
        RLC
        MOV B, A
        CPI 0FEh
        JNZ ST3_BIT0

        INX H
        MOV A, H
        CPI 0FFh
        JNZ ST3_LOOP
        MOV A, L
        CPI 0F0h
        JNZ ST3_LOOP

        ;=============================================================
        ; ЭТАП 4 (44--): Исполнение машинного кода прямо из ОЗУ (9000h)
        ;=============================================================
        MVI A, 44h
        STA 0FFF9h
        CALL SHOW_STAGE_BRIEF

        ; Копируем 16 байт исполняемого кода из ПЗУ в ОЗУ по адресу 9000h
        LXI H, RAM_EXEC_PAYLOAD
        LXI D, 9000h
        MVI B, 16
ST4_COPY:
        MOV A, M
        STAX D              ; Запись байта кода в ОЗУ через DMA
        INX H
        INX D
        DCR B
        JNZ ST4_COPY

        ; Вызываем подпрограмму в ОЗУ! (проверка выборки команд M1 из SRAM)
        MVI A, 3Ch          ; Тестовый аргумент
        CALL 9000h          ; Процессор уходит исполнять код из ОЗУ!
        CPI 0C3h            ; Подпрограмма в ОЗУ должна инвертировать A (~3Ch = C3h)
        MOV B, A            ; Если не C3h -> ошибка!
        MVI C, 0C3h
        LXI H, 9000h
        JNZ FAIL_REPORT

        ;=============================================================
        ; Все 4 этапа пройдены! Увеличиваем счётчик кругов и показываем его
        ;=============================================================
        LDA 0FFF8h
        INR A
        STA 0FFF8h

        ; Инвертируем SOD на осциллограф
        MOV B, A
        ANI 01h
        RRC                 ; Бит 0 -> бит 7 (SOD)
        ORI 40h             ; SDE = 1
        SIM

        ; Показываем [Номер круга 01..FF] [--] в течение ~0.6 сек
        MVI A, 120
SHOW_PASS_LOOP:
        PUSH PSW
        LDA 0FFF8h
        MOV D, A            ; Левые 2 цифры = номер завершённого круга
        MVI E, 0EEh         ; Правые 2 цифры = "--"
        CALL SCAN_LD1
        POP PSW
        DCR A
        JNZ SHOW_PASS_LOOP

        JMP MAIN_CYCLE

;---------------------------------------------------------------------
; Исполняемый блок для копирования в ОЗУ (9000h): инверсия A и возврат
;---------------------------------------------------------------------
RAM_EXEC_PAYLOAD:
        CMA                 ; 2Fh: A = ~A
        INR A               ; 3Ch
        DCR A               ; 3Dh
        NOP                 ; 00h
        NOP                 ; 00h
        RET                 ; C9h
        DB 0,0,0,0,0,0,0,0,0,0

;---------------------------------------------------------------------
; Краткий показ текущего этапа (11--, 22--, 33--, 44--) ~0.25 сек
;---------------------------------------------------------------------
SHOW_STAGE_BRIEF:
        MVI A, 50
SSB_L:
        PUSH PSW
        LDA 0FFF9h
        MOV D, A
        MVI E, 0EEh
        CALL SCAN_LD1
        POP PSW
        DCR A
        JNZ SSB_L
        RET

;---------------------------------------------------------------------
; Аварийный останов при ошибке:
; Попеременно (раз в ~0.8 сек) показывает:
; 1) 4-значный HEX-адрес сбоя (HL, например 84A0)
; 2) [Записано B (2 цифры)] [Считано C (2 цифры)]
;---------------------------------------------------------------------
FAIL_REPORT:
        MVI A, 40h          ; SOD = 0
        SIM
FAIL_BLINK:
        ; Фаза А: показываем адрес ошибки HL (4 цифры)
        MVI A, 150
FB_ADDR:
        PUSH PSW
        PUSH H
        PUSH B
        MOV D, H
        MOV E, L
        CALL SCAN_LD1
        POP B
        POP H
        POP PSW
        DCR A
        JNZ FB_ADDR

        ; Фаза Б: показываем [B = записано] [C = считано]
        MVI A, 150
FB_DATA:
        PUSH PSW
        PUSH H
        PUSH B
        MOV D, B
        MOV E, C
        CALL SCAN_LD1
        POP B
        POP H
        POP PSW
        DCR A
        JNZ FB_DATA

        JMP FAIL_BLINK

;---------------------------------------------------------------------
; Динамическая развёртка LD1 (активный 0 на портах 01h и 02h)
;---------------------------------------------------------------------
SCAN_LD1:
        ; Разряд 3 (левый)
        MVI A, 0Fh
        OUT 02h
        MOV A, D
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL GET_SEG
        OUT 01h
        MVI A, 07h
        OUT 02h
        CALL DELAY_FIXED

        ; Разряд 2
        MVI A, 0Fh
        OUT 02h
        MOV A, D
        ANI 0Fh
        CALL GET_SEG
        OUT 01h
        MVI A, 0Bh
        OUT 02h
        CALL DELAY_FIXED

        ; Разряд 1
        MVI A, 0Fh
        OUT 02h
        MOV A, E
        CPI 0EEh
        JZ DASH_1
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL GET_SEG
        JMP OUT_1
DASH_1:
        MVI A, 0BFh
OUT_1:
        OUT 01h
        MVI A, 0Dh
        OUT 02h
        CALL DELAY_FIXED

        ; Разряд 0 (правый)
        MVI A, 0Fh
        OUT 02h
        MOV A, E
        CPI 0EEh
        JZ DASH_0
        ANI 0Fh
        CALL GET_SEG
        JMP OUT_0
DASH_0:
        MVI A, 0BFh
OUT_0:
        OUT 01h
        MVI A, 0Eh
        OUT 02h
        CALL DELAY_FIXED

        MVI A, 0Fh
        OUT 02h
        RET

GET_SEG:
        PUSH H
        LXI H, SEGTAB
        ADD L
        MOV L, A
        JNC NO_CY
        INR H
NO_CY:
        MOV A, M
        POP H
        RET

DELAY_FIXED:
        MVI A, 70h
DLY_L:  DCR A
        JNZ DLY_L
        RET

SEGTAB:
        DB 0C0h, 0F9h, 0A4h, 0B0h, 099h, 092h, 082h, 0F8h
        DB 080h, 090h, 088h, 083h, 0C6h, 0A1h, 086h, 08Eh

        END
