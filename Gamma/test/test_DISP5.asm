;=====================================================================
; Тест ОЗУ (8000h..FFFFh) под display.v с АКТИВНЫМ НУЛЁМ (0 = горит)
; Порт 01h (SEG): D0=a .. D6=g, D7=dp ('0' = горит, '1' = погашен)
; Порт 02h (DIG): D0..D3 -> разряды 0..3 ('0' = вкл, '1' = выкл)
;=====================================================================

        ORG 0000h

START:
        LXI SP, 0FFFFh      ; Стек в самом верху ОЗУ
        MVI A, 0Fh          ; Гасим все разряды на старте
        OUT 02h

MAIN_LOOP:
        LXI H, 8000h        ; Начало ОЗУ (32 КБ: 8000h..FFFFh)

PAGE_LOOP:
        ; 1. Проверяем всю текущую страницу (256 байт, L = 00h..FFh)
TEST_BYTE:
        MVI B, 55h
        MOV M, B
        MOV C, M
        MOV A, C
        CMP B
        JNZ FAIL_HALT

        MVI B, 0AAh
        MOV M, B
        MOV C, M
        MOV A, C
        CMP B
        JNZ FAIL_HALT

        INR L
        JNZ TEST_BYTE

        ; 2. Страница проверена! Показываем [H] [--] ~0.4 сек
        MVI A, 80
SHOW_PAGE:
        PUSH PSW
        MOV D, H            ; Левые 2 цифры = старший байт адреса (80..FF)
        MVI E, 0EEh         ; Правые 2 цифры = "--"
        CALL SCAN_LD1
        POP PSW
        DCR A
        JNZ SHOW_PAGE

        INR H
        JNZ PAGE_LOOP
        JMP MAIN_LOOP

;---------------------------------------------------------------------
; Остановка при ошибке: вывод [B = записано] [C = считано]
;---------------------------------------------------------------------
FAIL_HALT:
        PUSH B
        MOV D, B            ; Левые 2 цифры = что записали
        MOV E, C            ; Правые 2 цифры = что считали
        CALL SCAN_LD1
        POP B
        JMP FAIL_HALT

;---------------------------------------------------------------------
; Динамическая развёртка LD1 (активный 0 на портах 01h и 02h)
;---------------------------------------------------------------------
SCAN_LD1:
        ; --- Разряд 3 (крайний левый, маска 07h = 0111b) ---
        MVI A, 0Fh          ; Сначала гасим все разряды (защита от засветки!)
        OUT 02h
        MOV A, D
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL GET_SEG
        OUT 01h
        MVI A, 07h          ; Включаем только разряд 3
        OUT 02h
        CALL DELAY_FIXED

        ; --- Разряд 2 (маска 0Bh = 1011b) ---
        MVI A, 0Fh
        OUT 02h
        MOV A, D
        ANI 0Fh
        CALL GET_SEG
        OUT 01h
        MVI A, 0Bh          ; Включаем только разряд 2
        OUT 02h
        CALL DELAY_FIXED

        ; --- Разряд 1 (маска 0Dh = 1101b) ---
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
        MVI A, 0BFh         ; 1011_1111b -> горит только сегмент g ('-')
OUT_1:
        OUT 01h
        MVI A, 0Dh          ; Включаем только разряд 1
        OUT 02h
        CALL DELAY_FIXED

        ; --- Разряд 0 (крайний правый, маска 0Eh = 1110b) ---
        MVI A, 0Fh
        OUT 02h
        MOV A, E
        CPI 0EEh
        JZ DASH_0
        ANI 0Fh
        CALL GET_SEG
        JMP OUT_0
DASH_0:
        MVI A, 0BFh         ; '-'
OUT_0:
        OUT 01h
        MVI A, 0Eh          ; Включаем только разряд 0
        OUT 02h
        CALL DELAY_FIXED

        ; Гасим все разряды перед выходом
        MVI A, 0Fh
        OUT 02h
        RET

;---------------------------------------------------------------------
; Поиск кода сегментов по цифре 0..F (активный 0: dp g f e d c b a)
;---------------------------------------------------------------------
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
        MVI A, 80h
DLY_LOOP:
        DCR A
        JNZ DLY_LOOP
        RET

; Таблица кодов LD1 с АКТИВНЫМ НУЛЁМ (0 = горит, 1 = погашен, dp=1)
SEGTAB:
        DB 0C0h ; 0
        DB 0F9h ; 1
        DB 0A4h ; 2
        DB 0B0h ; 3
        DB 099h ; 4
        DB 092h ; 5
        DB 082h ; 6
        DB 0F8h ; 7
        DB 080h ; 8
        DB 090h ; 9
        DB 088h ; A
        DB 083h ; b
        DB 0C6h ; C
        DB 0A1h ; d
        DB 086h ; E
        DB 08Eh ; F

        END
