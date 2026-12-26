; =====================================================================
; wtest_150.asm -- WTEST v1.0: тест скорости записи в ОЗУ (байтная /
; словная / бурст-пакетом слов) для комплекса CPLD+8085,
; дизайн o5ks41f-hwtx_swrx_timer150Hz, монитор ACdE v4.04t
; (вектор RST 7.5 = JMP TMISR, тик-счётчик в FF80h/FF81h).
;
; ИСТОЧНИК ВРЕМЕНИ: прерывания таймера RST 7.5 (меандр 150.0077 Гц =
; метка бита UART TX 4800 / 32; период 6.66624 мс;
; timer_rst75_div32.v). TMISR монитора v4.04t на каждый фронт
; инкрементирует TICKH:TICKL (FF81h:FF80h). WTEST снимает слепок тиков
; до/после фазы; длительность фазы = разность тиков (16 бит).
;
; ФАЗЫ записи (область 8100h..FEFFh = 32256 байт, циклически):
;   B  байтная   : MVI M,A (10T) + INX H (6T)          = 16T/байт
;   W  словная   : (MOV M,A (7T) + INX H (6T)) x 2     = 13T/байт
;   U  бурст слов: STAX B (7T) + INX B (6T)            = 13T/байт
;   U - "пакет слов": непрерывный поток STAX B (адрес в BC, данные в
;   A) без перезагрузки указателя - предельный темп записи 8085.
;   Арбитр CPLD (HOLD/HLDA-DMA на каждую запись CPU в память) может
;   выровнять темп фаз - это и измеряем.
;
; Фаза длится >= TICKS_MIN (45) тиков (~300 мс) И >= 1 полного прохода
; области -> дискретность времени <= 1/45 ~ 2.2%.
;
; СКОРОСТЬ: v [байт/с] = BYT x 150 / TICK
;   (1e6/6666.24 = 150.0075; константа 150 -> погрешность -0.005%,
;    пренебрежимо мала против дискретности тика 2.2%).
;   BYT <= 96768 (24 бита, счётчик BYTU:BYTH:BYTL),
;   M = BYT x 150 <= 14515200 < 2^24, v <= 241920 (18 бит).
;
; ВЫВОД в терминал (аппаратный TX 4800 8N1, порт 08h / TXRDY 04h D5):
;   RAM write speed test (RST7.5 150Hz timer)
;   B  197485 bytes/s    (пример; печатается измеренное)
;   W  241920 bytes/s
;   U  241920 bytes/s
;   done
; Индикатор LD1: во время фаз '1'/'2'/'3' (номер фазы), в конце 'd'.
;
; ЗАПУСК: загрузить wtest_150.hex (ORG 8000h) в ОЗУ командой :HEX,
; затем G 8000 в терминале (или клавиша E на плате при ADDR=8000).
; Возврат в монитор по RET. Переменные WTEST: FF90h..FF9Fh (вне
; HEXBUF FF00h..FF7Fh, вне стека FFE0h вниз, вне TICK FF80h..FF81h).
; =====================================================================

; ---- Порты (дизайн hwtx_swrx_timer150Hz) ----
SEGP    EQU 01h             ; сегменты LD1 (активный 0)
DIGP    EQU 02h             ; разряды LD1 / колонки клавиатуры
KBP     EQU 04h             ; OUT: D7=SND; IN: D5=TXRDY
TXP     EQU 08h             ; аппаратный UART TX 4800
TXRDY   EQU 20h             ; маска D5 в IN 04h

; ---- Переменные монитора v4.04t (только читаем) ----
TICKL   EQU 0FF80h          ; тики RST 7.5 (младший) - пишет TMISR
TICKH   EQU 0FF81h          ; тики RST 7.5 (старший) - пишет TMISR

; ---- Переменные WTEST (FF90h..FF9Fh) ----
BYTL    EQU 0FF90h          ; счётчик байт фазы (младший байт)
BYTH    EQU 0FF91h          ; (средний)
BYTU    EQU 0FF92h          ; (старший): 24 бита всего
T0L     EQU 0FF93h          ; тики фазы: заполняется PH_FIN (разность)
T0H     EQU 0FF94h
WCH     EQU 0FF95h          ; буква фазы 'B'/'W'/'U'
WGD0    EQU 0FF96h          ; глиф левого разряда LD1 (код GTBL)
; --- буферы арифметики (M/Q/R/Y, 24-битные) ---
MD0     EQU 0FF97h          ; делимое-слагаемое (24 бита MD2:MD1:MD0)
MD1     EQU 0FF98h
MD2     EQU 0FF99h
QR0     EQU 0FF9Ah          ; M-аккумулятор -> частное (QR2:QR1:QR0)
QR1     EQU 0FF9Bh
QR2     EQU 0FF9Ch
RR0     EQU 0FF9Dh          ; остаток R (16 бит RR1:RR0)
RR1     EQU 0FF9Eh
; Y (делитель) - сам T0H:T0L (читаем прямо оттуда)

; ---- Константы ----
TICKS_MIN EQU 45            ; мин. тиков на фазу (~300 мс)
WRBASE  EQU 8400h           ; начало области записи (конец FEFFh+1);
                            ; ВЫШЕ конца образа WTEST (~8364h), иначе
                            ; фаза затирает собственный код

; 7-сегментные глифы (код таблицы GTBL монитора: 0 = горит)
G1      EQU 06h             ; '1'
G2      EQU 5Bh             ; '2'
G3      EQU 4Fh             ; '3'
Gd      EQU 5Eh             ; 'd'

        ORG 8000h

; =====================================================================
; WSTART: точка входа (G 8000)
; =====================================================================
WSTART:
        MVI A, 0Fh          ; гасим разряды и колонки клавиатуры
        OUT DIGP             ; (монитор при GO уже погасил; повтор не мешает)
        MVI A, 0FFh
        OUT SEGP
        XRA A
        OUT KBP             ; зуммер off

        LXI H, MSG0
        CALL TX_STR          ; баннер

        ; ---- фаза B: байтная ----
        MVI A, 'B'
        STA WCH
        MVI A, G1
        STA WGD0
        CALL WSHOW           ; '1' на индикаторе
        CALL WRBYTE_PH
        CALL PR_SPEED

        ; ---- фаза W: словная ----
        MVI A, 'W'
        STA WCH
        MVI A, G2
        STA WGD0
        CALL WSHOW
        CALL WRWORD_PH
        CALL PR_SPEED

        ; ---- фаза U: бурст (пакет слов) ----
        MVI A, 'U'
        STA WCH
        MVI A, G3
        STA WGD0
        CALL WSHOW
        CALL WRBURST_PH
        CALL PR_SPEED

        ; ---- завершение ----
        LXI H, MSGDONE
        CALL TX_STR
        MVI A, Gd           ; 'd' на индикаторе
        STA WGD0
        CALL WSHOW
        RET                 ; -> RET_FROM_USER монитора (OK + меню)

; =====================================================================
; ФАЗЫ ЗАПИСИ (по одной на область 8100h..FEFFh)
; =====================================================================

; --- фаза B: байтная запись MVI M,A + INX H ---
WRBYTE_PH:
        CALL PH_INIT
        LXI H, WRBASE
WRB_LP:
        MVI M, 0A5h          ; запись байта (10T)
        INX H                ; (6T)
        CALL INCBYT
        CALL CHKPH_H         ; CY=1: конец фазы; Z=1: рестарт HL
        JNC WRB_CHK
        JMP PH_FIN
WRB_CHK:
        JZ WRB_RST           ; Z=1: проход завершён, тиков мало
        JMP WRB_LP
WRB_RST:
        LXI H, WRBASE        ; рестарт указателя (новый проход)
        JMP WRB_LP

; --- фаза W: словная (слово = 2 байта подряд по HL) ---
WRWORD_PH:
        CALL PH_INIT
        LXI H, WRBASE
        MVI A, 0A5h
WRW_LP:
        MOV M, A            ; младший байт слова (7T)
        INX H               ; (6T)
        MOV M, A            ; старший байт слова (7T)
        INX H               ; (6T)
        CALL INCBYT
        CALL INCBYT
        CALL CHKPH_H
        JNC WRW_CHK
        JMP PH_FIN
WRW_CHK:
        JZ WRW_RST
        JMP WRW_LP
WRW_RST:
        LXI H, WRBASE
        JMP WRW_LP

; --- фаза U: бурст-пакет слов: STAX B + INX B ---
WRBURST_PH:
        CALL PH_INIT
        LXI B, WRBASE
        MVI A, 0A5h
WRU_LP:
        STAX B              ; запись по (BC) (7T)
        INX B               ; (6T)
        CALL INCBYT
        CALL CHKPH_B
        JNC WRU_CHK
        JMP PH_FIN
WRU_CHK:
        JZ WRU_RST
        JMP WRU_LP
WRU_RST:
        LXI B, WRBASE
        JMP WRU_LP

; =====================================================================
; PH_INIT: обнулить счётчик байт; T0 = TICK (слепок ДО старта тиков);
;          разрешить RST 7.5 (M7.5=0) + EI
; =====================================================================
PH_INIT:
        XRA A
        STA BYTL
        STA BYTH
        STA BYTU
        LDA TICKL
        STA T0L             ; T0 = TICK (снимаем ДО EI)
        LDA TICKH
        STA T0H
        ; SIM 0DBh (биты 8085: D0=M5.5, D1=M6.5, D2=M7.5):
        ; MSE=1, R7.5=1 (сброс защёлки), M7.5=0 (таймер РАЗРЕШЁН),
        ; M6.5=1 (терминал замаскирован - строк не ждём), M5.5=1
        ; (RST5.5-пин P78 = PGND в этом дизайне, разблок запрещён!)
        MVI A, 0DBh
        SIM
        EI
        RET

; =====================================================================
; PH_FIN: DI + маска таймера; тики фазы = TICK - T0 -> T0H:T0L
; =====================================================================
PH_FIN:
        DI
        MVI A, 0DFh         ; MSE=1, M7.5=1: тики остановлены, M5.5/M6.5 тоже
        SIM
        ; 16-бит разность (TICKH:TICKL) - (T0H:T0L) -> T0H:T0L
        LDA TICKL
        MOV E, A            ; E = TICKL
        LDA T0L
        MOV C, A            ; C = T0L
        MOV A, E
        SUB C               ; A = TICKL - T0L, CY = заём
        STA T0L
        LDA TICKH
        MOV E, A
        LDA T0H
        MOV C, A
        MOV A, E
        SBB C               ; A = TICKH - T0H - заём
        STA T0H             ; T0H:T0L = тики фазы (>= 45)
        RET

; =====================================================================
; INCBYT: +1 к 24-битному счётчику BYTU:BYTH:BYTL
; =====================================================================
INCBYT:
        LDA BYTL
        ADI 1
        STA BYTL
        RNZ
        LDA BYTH
        ADI 1
        STA BYTH
        RNZ
        LDA BYTU
        ADI 1
        STA BYTU
        RET

; =====================================================================
; CHKPH_H / CHKPH_B: конец фазы?  CY=1 -> да
; Полный проход области: после записи байта по FEFFh указатель
; достигает FF00h (старший байт = FFh). При этом:
;   - тиков с момента старта >= TICKS_MIN -> CY=1 (конец фазы);
;   - иначе -> рестарт указателя на WRBASE (циклический проход,
;     системная зона FF00h..FFFFh НЕ трогается) и продолжение.
; ВЫЗЫВАЕТСЯ НА КАЖДЫЙ БАЙТ (одинаковое удорожание во всех фазах -
; честное сравнение темпа).
; ВНИМАНИЕ: выход "продолжаем" обязан вернуть CY=0: CPI оставляет
; CY=1 при A<0FFh, поэтому после JNZ явно гасим CY (XRA A -> CY=0).
; =====================================================================
CHKPH_H:
        MOV A, H            ; фазы B/W: указатель HL
        CPI 0FFh
        JNZ CHKPH_NO        ; проход не завершён: CY=0
        JMP CHK_TICKS
CHKPH_B:
        MOV A, B            ; фаза U: указатель BC
        CPI 0FFh
        JNZ CHKPH_NO
        JMP CHK_TICKS       ; B == FFh: полный проход - к проверке тиков

CHKPH_NO:
        XRA A               ; A = 0, CY = 0 (XRA сбрасывает CY)
        INR A               ; A = 1: Z=0, CY не тронут -> "пишем дальше"
        RET

CHK_TICKS:
        ; DE = (TICKH:TICKL) - (T0H:T0L) без записи в память
        LDA TICKL
        MOV E, A
        LDA T0L
        MOV C, A
        MOV A, E
        SUB C               ; A = TICKL - T0L, CY = заём
        MOV E, A            ; E = младший байт разности
        LDA TICKH
        MOV D, A
        LDA T0H
        MOV C, A
        MOV A, D
        SBB C               ; A = TICKH - T0H - заём
        MOV D, A            ; DE = тики фазы (16 бит)
        ; DE >= TICKS_MIN ?
        MOV A, D
        ORA A
        JNZ CHKT_END         ; тиков > 255 - точно конец
        MOV A, E
        CPI TICKS_MIN
        JC CHK_RESTART       ; тиков < 45: рестарт указателя (CY=0)
        STC                 ; тиков >= 45: конец фазы
        RET
CHK_RESTART:
        ; рестарт указателя на WRBASE; вызыватель вернётся в цикл
        ; (CY=0), где WRB_LP/WRW_LP/WRU_LP перезагрузят WRBASE? НЕТ:
        ; рестарт здесь: HL или BC := WRBASE. Кто вызвал - узнаём по
        ; сохранённому в CHK_TICKS регистру? Проще: рестарт делает
        ; САМ цикл: вернём CY=0 + особый флаг... ЕЩЁ ПРОЩЕ: рестарт
        ; указателя в общем виде невозможен (не знаем, чей указатель),
        ; поэтому циклы сами перезагружают: вернём Z=1 как признак
        ; "рестарт" (CY=0, Z=1), цикл при Z=1 перезагрузит указатель.
        ; DE==пройдено: XRA A -> Z=1, CY=0:
        XRA A               ; A=0 -> Z=1, CY=0 (признак рестарта)
        RET
CHKT_END:
        STC
        RET

; =====================================================================
; PR_SPEED: печать строки фазы: "X  NNNNNN bytes/s" + CR/LF
;   X = WCH; NNNNNN = v = BYT x 150 / TICK (TICK = T0H:T0L)
; Шаги:
;   1) QR(24) = BYT x 150: QR = (BYT<<7)+(BYT<<4)+(BYT<<2)+(BYT<<1)
;      (MD - слагаемое-буфер: MD = BYT, сдвиги, ADDQR)
;   2) Q(24) = QR / (T0H:T0L): DIV24 (частное в QR, остаток в RR)
;   3) печать QR десятично (PR_DEC24) + суффикс " bytes/s"
; =====================================================================
PR_SPEED:
        MVI A, 0Dh
        CALL TXW
        MVI A, 0Ah
        CALL TXW
        LDA WCH
        CALL TXW
        MVI A, ' '
        CALL TXW
        MVI A, ' '
        CALL TXW

        ; ---- 1) QR = BYT x 150 (150 = 128+16+4+2) ----
        XRA A                ; QR = 0
        STA QR0
        STA QR1
        STA QR2
        CALL CPMDB          ; MD = BYT
        MVI C, 7
        CALL SHLMD          ; MD = BYT << 7
        CALL ADDQR          ; QR += MD
        CALL CPMDB          ; MD = BYT << 4:
        MVI C, 4
        CALL SHLMD
        CALL ADDQR
        CALL CPMDB          ; MD = BYT << 2:
        MVI C, 2
        CALL SHLMD
        CALL ADDQR
        CALL CPMDB          ; MD = BYT << 1:
        MVI C, 1
        CALL SHLMD
        CALL ADDQR          ; QR = BYT x 150

        ; ---- 2) DIV24: QR / (T0H:T0L) -> QR (частное) ----
        CALL DIV24

        ; ---- 3) печать QR (десятичное, до 6 цифр) ----
        CALL PR_DEC24

        LXI H, MSGUN         ; " bytes/s" + CR LF
        CALL TX_STR
        RET

; ---- CPMDB: MD2:MD1:MD0 := BYTU:BYTH:BYTL ----
CPMDB:
        LDA BYTL
        STA MD0
        LDA BYTH
        STA MD1
        LDA BYTU
        STA MD2
        RET

; ---- SHLMD: MD <<= 1, C раз (C портится; вход CY = 0) ----
SHLMD:
        XRA A               ; A = 0 (CY не определён - чистим)
        ; 24-битный сдвиг MD влево: младший байт первым (бит из CY)
        LDA MD0
        ADD A               ; MD0 <<= 1 (вход CY=0)
        STA MD0
        LDA MD1
        RAL                 ; MD1 = (MD1<<1)|CY(из MD0)
        STA MD1
        LDA MD2
        RAL                 ; MD2 = (MD2<<1)|CY(из MD1); старш. бит - в CY
        STA MD2             ; (переполнение MD не грозит: BYT*128 < 2^24)
        DCR C
        JNZ SHLMD
        RET

; ---- ADDQR: QR2:QR1:QR0 += MD2:MD1:MD0 ----
ADDQR:
        LDA MD0
        MOV E, A            ; E = MD0
        LDA QR0
        ADD E
        STA QR0
        LDA MD1
        MOV E, A            ; E = MD1
        LDA QR1
        ADC E
        STA QR1
        LDA MD2
        MOV E, A            ; E = MD2
        LDA QR2
        ADC E
        STA QR2
        RET

; =====================================================================
; DIV24: QR(24) / Y(16) -> QR = частное, RR = остаток
;   Y = T0H:T0L (тики фазы; после PH_FIN = длительность в тиках)
; Алгоритм (сдвиг-вычитание, 24 итерации):
;   RR = 0; MD = 0 (частное);
;   24 раза: бит = старший бит QR; QR <<= 1;
;            RR = (RR << 1) | бит;
;            если RR >= Y: RR -= Y; MD = (MD << 1) | 1
;            иначе MD <<= 1
;   QR := MD (частное)
; =====================================================================
DIV24:
        ; RR = 0
        XRA A
        STA RR0
        STA RR1
        ; MD = 0 (аккумулятор частного)
        STA MD0
        STA MD1
        STA MD2
        MVI C, 24           ; счётчик бит (C!)
DIV24_LP:
        ; --- бит = старший бит QR; QR <<= 1 (втягиваем 0 в бит 0) ---
        ; Порядок сдвига влево: МЛАДШее слово первым (перенос от QR0
        ; к QR2 через CY). Сначала снимаем старший бит QR2 в B.
        LDA QR2
        RLC                 ; старший бит QR2 -> CY (сохранить!)
        MOV B, A            ; временно: B = QR2<<1 (без переноса) - НЕТ:
        ; делаем аккуратно: после RLC A = QR2<<1, CY = старший бит.
        ; Нам нужно: (а) бит в регистре, (б) QR = QR<<1 (24 бита).
        ; (а): снимем бит сразу:
        PUSH PSW            ; сохранить CY = снятый старший бит QR2
        ; (б): сдвиг 24-бит влево: QR0 первым!
        XRA A               ; CY = 0 (очистить вход для QR0)
        LDA QR0
        RAL                 ; QR0 = (QR0<<1)|0; CY = старший бит QR0
        STA QR0
        LDA QR1
        RAL                 ; QR1 = (QR1<<1)|CY(из QR0)
        STA QR1
        LDA QR2
        RAL                 ; QR2 = (QR2<<1)|CY(из QR1); НО старший
        STA QR2             ; бит QR2 при этом затёрт смещением
        POP PSW             ; восстановить CY = снятый бит делимого
        MVI A, 0
        ACI 0               ; A = CY (0/1)
        MOV B, A            ; B = бит делимого
        ; --- RR = (RR << 1) | бит ---
        ; 16-битный сдвиг влево: сначала RR0 (старший бит -> CY, бит
        ; вставляется в младший), затем RR1 = (RR1<<1)|CY.
        ; Перенос из RR0 сохраняем в E ДО вставки бита (ORA сбрасывает
        ; CY, поэтому бит переноса фиксируем заранее).
        LDA RR0
        ADD A               ; RR0 <<= 1; CY = старший бит RR0 (перенос)
        MOV E, A            ; E = сдвинутый RR0 (перенос уже в CY)
        MVI A, 0
        ACI 0               ; A = CY (0/1) - перенос из RR0
        MOV D, A            ; D = перенос
        MOV A, E
        ORA B               ; вставка бита делимого в младший бит RR0
        STA RR0             ; (ORA сбросил CY - перенос уже в D)
        LDA RR1
        ADD A               ; RR1 <<= 1; CY = старший бит RR1
        MOV E, A            ; (старший бит RR1 теряется: R < Y <= 65535)
        MOV A, D            ; A = перенос из RR0
        ORA E               ; RR1 | перенос в младший бит
        STA RR1
        ; --- MD <<= 1 (частное; потом при вычитании MD |= 1) ---
        ; 24-битный сдвиг влево: MD0 ПЕРВЫМ (его старший бит -> CY),
        ; затем MD1 = (MD1<<1)|CY, затем MD2 = (MD2<<1)|CY.
        ; (перенос из RR не нужен: бит делимого уже в B; вход CY
        ; перезатрётся - не важен)
        LDA MD0
        ADD A               ; MD0 <<= 1; CY = старший бит MD0
        STA MD0
        LDA MD1
        RAL                 ; MD1 = (MD1<<1)|CY(из MD0)
        STA MD1
        LDA MD2
        RAL                 ; MD2 = (MD2<<1)|CY(из MD1)
        STA MD2
        ; --- сравнение RR (RR1:RR0) с Y (T0H:T0L): RR >= Y? ---
        ; 16-бит сравнение через вычитание во временную пару:
        ; A=RR1 - T0H (SUB); если A<0 (CY=1) -> RR < Y;
        ; если A>0 -> RR > Y; если A=0 -> сравнить RR0 - T0L (CY=0 -> GE)
        LDA T0H
        MOV D, A            ; D = Y_hi
        LDA RR1
        SUB D               ; A = RR1 - Y_hi, CY = заём
        JC DIV24_NEXT       ; RR1 < Y_hi -> RR < Y: бит частного = 0
        JNZ DIV24_GE        ; RR1 > Y_hi -> RR > Y: вычитаем
        ; RR1 == Y_hi: сравнить младшие байты
        LDA T0L
        MOV D, A            ; D = Y_lo
        LDA RR0
        SUB D               ; A = RR0 - Y_lo, CY = заём
        JC DIV24_NEXT       ; RR0 < Y_lo -> RR < Y: бит частного = 0
        ; --- RR >= Y: RR -= Y; MD |= 1 ---
DIV24_GE:
        LDA T0L
        MOV D, A            ; D = Y_lo
        LDA RR0
        SUB D
        STA RR0
        LDA T0H
        MOV D, A            ; D = Y_hi (SBB учтёт CY от младшего)
        LDA RR1
        SBB D
        STA RR1
        LDA MD0
        ORI 1
        STA MD0
DIV24_NEXT:
        DCR C
        JNZ DIV24_LP
        ; QR := MD (частное)
        LDA MD0
        STA QR0
        LDA MD1
        STA QR1
        LDA MD2
        STA QR2
        RET

; =====================================================================
; PR_DEC24: печать QR2:QR1:QR0 (24 бита, <= 999999) десятично
;   вычитанием степеней 10: 100000, 10000, 1000, 100, 10, 1
;   (24-битные константы-степени хранятся в таблице DECPOW)
; =====================================================================
PR_DEC24:
        ; печатаем без ведущих нулей; если QR = 0 - печатаем один '0'
        ; признак "уже печатали цифру" - в регистре C (1 = была цифра;
        ; E затирается временными значениями в PRD_RESTORE!)
        MVI C, 0
        ; D = число оставшихся степеней (счётчик цикла)
        MVI D, 6
        ; HL = таблица степеней DECPOW (6 x 3 байта, старшие вперёд)
        LXI H, DECPOW
PRD_LP:
        ; MD = очередная степень (3 байта из таблицы)
        MOV A, M
        STA MD2
        INX H
        MOV A, M
        STA MD1
        INX H
        MOV A, M
        STA MD0
        INX H
        ; счётчик цифры - в регистре B (C не используется: MD уже в буфере)
        MVI B, 0            ; B = счётчик цифры 0..9
PRD_LOOP:
        ; QR -= MD (24 бита); заём -> восстановить и перейти к печати
        LDA MD0
        MOV E, A
        LDA QR0
        SUB E
        STA QR0
        LDA MD1
        MOV E, A
        LDA QR1
        SBB E
        STA QR1
        LDA MD2
        MOV E, A
        LDA QR2
        SBB E
        STA QR2
        JC PRD_RESTORE      ; заём: QR < MD - конец вычитаний
        INR B               ; (B = счётчик цифр 0..9)
        JMP PRD_LOOP

PRD_RESTORE:
        ; восстановить QR (последнее вычитание не прошло):
        ; QR += MD (через регистр E)
        LDA MD0
        MOV E, A
        LDA QR0
        ADD E
        STA QR0
        LDA MD1
        MOV E, A
        LDA QR1
        ADC E
        STA QR1
        LDA MD2
        MOV E, A
        LDA QR2
        ADC E
        STA QR2
        ; печать цифры B; лидирующие нули пропускаем (B=0 и C=0)
        MOV A, B
        ORA C               ; цифра != 0 ИЛИ уже печатали?
        JZ PRD_SKIP
        MVI C, 1            ; уже печатали
        MOV A, B
        ADI '0'
        CALL TXW
PRD_SKIP:
        ; следующая степень (D итераций)
        DCR D
        JNZ PRD_LP
        ; если ни одной цифры не напечатали (QR = 0) - печатаем '0'
        MOV A, C
        ORA A
        RNZ
        MVI A, '0'
        CALL TXW
        RET

; =====================================================================
; TX-подпрограммы (идиомы монитора v4.04; TXW сохраняет ВСЕ регистры)
; =====================================================================
TXW:
        PUSH PSW
        PUSH B
        PUSH D
        PUSH H
        MOV E, A
TXW_W:
        IN KBP
        ANI TXRDY
        JZ TXW_W
        MOV A, E
        OUT TXP
        POP H
        POP D
        POP B
        POP PSW
        RET

TX_STR:
        MOV A, M
        ORA A
        RZ
        PUSH H
        CALL TXW
        POP H
        INX H
        JMP TX_STR

; ---------------- индикатор ----------------
WSHOW:
        LDA WGD0
        CMA
        OUT SEGP
        MVI A, 07h          ; левый разряд LD1 (dig3=0)
        OUT DIGP
        RET

; ---------------- сообщения ----------------
MSG0:   DB 'RAM write speed test (RST7.5 150Hz timer)', 0Dh, 0Ah, 00h
MSGUN:  DB ' bytes/s', 0Dh, 0Ah, 00h
MSGDONE: DB 'done', 0Dh, 0Ah, 00h

; ---------------- таблица степеней 10 (24 бита, старший вперёд) ------
DECPOW: DB 01h, 86h, 0A0h   ; 100000 = 0x186A0
        DB 00h, 27h, 10h    ;  10000 = 0x2710
        DB 00h, 03h, 0E8h   ;   1000 = 0x3E8
        DB 00h, 00h, 64h    ;    100 = 0x64
        DB 00h, 00h, 0Ah    ;     10 = 0xA
        DB 00h, 00h, 01h    ;      1 = 0x1

END
