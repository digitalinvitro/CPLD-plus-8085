;=====================================================================
; Тест матричной клавиатуры 5x4 (порт 04h) с выводом на LD1 (01h/02h)
; OUT 04h: колонки 01h, 02h, 04h, 08h ('1' = активна, ост. Hi-Z)
; IN  04h: ряды D4..D0 ('1' = кнопка нажата)
;=====================================================================

        ORG 0000h

START:
        LXI SP, 0FFF0h
        MVI A, 0Fh
        OUT 02h             ; Гасим дисплей на старте

MAIN_LOOP:
        MVI B, 01h          ; Маска колонки: 01h -> 02h -> 04h -> 08h
        MVI C, 00h          ; Номер колонки: 0, 1, 2, 3

SCAN_COLS:
        MOV A, B
        OUT 04h             ; Активируем текущую колонку (порт KBCOL)
        NOP                 ; Пауза на установление уровня через R21-R25
        IN  04h             ; Считываем состояние рядов (порт KBROW)
        ANI 1Fh             ; Оставляем только биты D4..D0
        JNZ KEY_PRESSED     ; Если не ноль — найдена нажатая кнопка!

        INR C               ; Следующий номер колонки
        MOV A, B
        RLC
        MOV B, A
        CPI 10h             ; Прошли все 4 колонки (01, 02, 04, 08)?
        JNZ SCAN_COLS

        ; Кнопки не нажаты -> выводим "----"
        MVI D, 0EEh
        MVI E, 0EEh
        CALL SCAN_LD1
        JMP MAIN_LOOP

;---------------------------------------------------------------------
; Обработка нажатия: C = колонка (0..3), A = маска ряда (01..10h)
;---------------------------------------------------------------------
KEY_PRESSED:
        MOV E, A            ; Правые 2 цифры = байт рядов (01, 02, 04, 08, 10)
        MOV A, C
        RLC
        RLC
        RLC
        RLC                 ; Переносим номер колонки (0..3) в старший полубайт D
        MOV D, A            ; Левые 2 цифры = [Колонка 0..3][0]
        CALL SCAN_LD1
        JMP MAIN_LOOP

;---------------------------------------------------------------------
; Динамическая развёртка LD1 (0Eh = левый, 0Dh, 0Bh, 07h = правый)
;---------------------------------------------------------------------
SCAN_LD1:
        ; Разряд 0 (крайний левый)
        MVI A, 0Fh
        OUT 02h
        MOV A, D
        CPI 0EEh
        JZ DASH_3
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL GET_SEG
        JMP OUT_3
DASH_3:
        MVI A, 0BFh
OUT_3:
        OUT 01h
        MVI A, 0Eh
        OUT 02h
        CALL DELAY_FIXED

        ; Разряд 1
        MVI A, 0Fh
        OUT 02h
        MOV A, D
        CPI 0EEh
        JZ DASH_2
        ANI 0Fh
        CALL GET_SEG
        JMP OUT_2
DASH_2:
        MVI A, 0BFh
OUT_2:
        OUT 01h
        MVI A, 0Dh
        OUT 02h
        CALL DELAY_FIXED

        ; Разряд 2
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
        MVI A, 0Bh
        OUT 02h
        CALL DELAY_FIXED

        ; Разряд 3 (крайний правый)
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
        MVI A, 07h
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
