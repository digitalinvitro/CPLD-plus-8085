;=====================================================================
; Стресс-тест 16-битных операций словами в ОЗУ (SHLD, LHLD, PUSH, POP, XTHL)
; Порядок разрядов LD1: 0Eh (левый), 0Dh, 0Bh, 07h (правый)
;=====================================================================

        ORG 0000h

START:
        LXI SP, 0FFF0h
        MVI A, 0Fh
        OUT 02h

        XRA A
        STA 0FFF8h          ; Счётчик пройденных кругов = 0

WORD_MAIN:
        ;=============================================================
        ; ТЕСТ 1 (E1): Сплошная выгрузка/загрузка словами SHLD / LHLD
        ;=============================================================
        LXI B, 1234h

SHLD_LOOP:
        MOV H, B
        MOV L, C
        SHLD 8100h          ; 2 DMA-записи подряд
        SHLD 0FE00h         ; 2 DMA-записи подряд

        LXI H, 0000h
        LHLD 8100h
        MOV A, L
        CMP C
        JNZ FAIL_E1
        MOV A, H
        CMP B
        JNZ FAIL_E1

        LXI H, 0000h
        LHLD 0FE00h
        MOV A, L
        CMP C
        JNZ FAIL_E1
        MOV A, H
        CMP B
        JNZ FAIL_E1

        INX B
        MOV A, C
        CPI 34h
        JNZ SHLD_LOOP

        ;=============================================================
        ; ТЕСТ 2 (E2): Пакетный PUSH / POP по стеку (6 байт подряд)
        ;=============================================================
        LXI SP, 0FF00h

        LXI B, 0A55Ah
        LXI D, 3CC3h
        LXI H, 0F00Fh

        PUSH B              ; 2 DMA-записи подряд
        PUSH D              ; 2 DMA-записи подряд
        PUSH H              ; 2 DMA-записи подряд

        LXI B, 0000h
        LXI D, 0000h
        LXI H, 0000h

        POP H               ; Должно вернуться 0F00Fh
        POP D               ; Должно вернуться 3CC3h
        POP B               ; Должно вернуться 0A55Ah

        LXI SP, 0FFF0h

        ; Проверяем B (A5h) и C (5Ah)
        MOV A, B
        CPI 0A5h
        JNZ FAIL_E2
        MOV A, C
        CPI 5Ah
        JNZ FAIL_E2

        ; Проверяем E (C3h) и D (3Ch)
        MOV A, E
        CPI 0C3h
        JNZ FAIL_E2
        MOV A, D
        CPI 3Ch
        JNZ FAIL_E2

        ; Проверяем H (F0h) и L (0Fh)
        MOV A, H
        CPI 0F0h
        JNZ FAIL_E2
        MOV A, L
        CPI 0Fh
        JNZ FAIL_E2

        ;=============================================================
        ; ТЕСТ 3 (E3): Команда XTHL (2 чтения + 2 DMA-записи за 1 команду)
        ;=============================================================
        LXI H, 55AAh
        PUSH H
        LXI H, 0AA55h

        XTHL                ; Теперь HL = 55AAh, (SP) = AA55h
        MOV A, H
        CPI 55h
        JNZ FAIL_E3
        MOV A, L
        CPI 0AAh
        JNZ FAIL_E3

        POP H               ; Возвращаем (SP) = AA55h
        MOV A, H
        CPI 0AAh
        JNZ FAIL_E3
        MOV A, L
        CPI 55h
        JNZ FAIL_E3

        ;=============================================================
        ; Все 16-битные тесты пройдены!
        ;=============================================================
        LDA 0FFF8h
        INR A
        STA 0FFF8h

        ANI 01h
        RRC
        ORI 40h
        SIM

        MVI A, 60
SHOW_OK:
        PUSH PSW
        LDA 0FFF8h
        MOV D, A            ; Левые 2 цифры = номер круга (01..FF)
        MVI E, 0EEh         ; Правые 2 цифры = "--"
        CALL SCAN_LD1
        POP PSW
        DCR A
        JNZ SHOW_OK

        JMP WORD_MAIN

;---------------------------------------------------------------------
; Точки входа при сбое каждого этапа
;---------------------------------------------------------------------
FAIL_E1:
        MVI D, 0E1h
        JMP WORD_FAIL
FAIL_E2:
        MVI D, 0E2h
        JMP WORD_FAIL
FAIL_E3:
        MVI D, 0E3h

WORD_FAIL:
        MOV E, A            ; Правые 2 цифры = сбойный байт из A
        MVI A, 40h
        SIM
WF_LOOP:
        PUSH D
        CALL SCAN_LD1
        POP D
        JMP WF_LOOP

;---------------------------------------------------------------------
; Развёртка LD1 слева направо: 0Eh (левый), 0Dh, 0Bh, 07h (правый)
;---------------------------------------------------------------------
SCAN_LD1:
        ; Разряд 0 (крайний левый, 0Eh)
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
        MVI A, 0Eh
        OUT 02h
        CALL DELAY_FIXED

        ; Разряд 1 (0Dh)
        MVI A, 0Fh
        OUT 02h
        MOV A, D
        ANI 0Fh
        CALL GET_SEG
        OUT 01h
        MVI A, 0Dh
        OUT 02h
        CALL DELAY_FIXED

        ; Разряд 2 (0Bh)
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

        ; Разряд 3 (крайний правый, 07h)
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
