; =====================================================================
; prog_v4_naive.asm — ПРОГРАММА B: НАИВНЫЙ протокол обновления дисплея
;
; Каждый кадр = 13 бит (маркер '0' + seg[7:0] + dig[3:0]) вдвигается
; ПОДРЯД, без предварительного гашения OUT 02h и без паузы-удержания.
; Развернуто (unroll) для точного контроля: 4 цифры x 13 бит.
;
; Цель: измерить % времени, когда на пинах seg/dig видна "чистая"
; цифра, а когда фантомный мусор переходного окна (старые биты
; blank_ff/dig в верхней части цепочки + новые биты в нижней).
;
; Коды: '0'=C0h '1'=F9h '2'=A4h '3'=B0h; разряды активны 0:
;   dig0=1110, dig1=1101, dig2=1011, dig3=0111 (порядок вдвигания
;   dig3,dig2,dig1,dig0).
; Порядок битов кадра: 0, seg7..seg0, dig3..dig0 (MSB вперёд).
; =====================================================================

        ORG 0000h
START:  DI

; ---------- цифра 0: маркер 0, seg=C0h (11000000), dig=1110 ----------
        MVI A,00h
        OUT 01h             ; маркер 0
        MVI A,80h           ; seg7=1
        OUT 01h
        MVI A,80h           ; seg6=1
        OUT 01h
        MVI A,00h           ; seg5=0
        OUT 01h
        MVI A,00h           ; seg4=0
        OUT 01h
        MVI A,00h           ; seg3=0
        OUT 01h
        MVI A,00h           ; seg2=0
        OUT 01h
        MVI A,00h           ; seg1=0
        OUT 01h
        MVI A,00h           ; seg0=0
        OUT 01h
        MVI A,80h           ; dig3=1
        OUT 01h
        MVI A,80h           ; dig2=1
        OUT 01h
        MVI A,80h           ; dig1=1
        OUT 01h
        MVI A,00h           ; dig0=0
        OUT 01h

; ---------- цифра 1: маркер 0, seg=F9h (11111001), dig=1101 ----------
        MVI A,00h
        OUT 01h
        MVI A,80h           ; seg7=1
        OUT 01h
        MVI A,80h           ; seg6=1
        OUT 01h
        MVI A,80h           ; seg5=1
        OUT 01h
        MVI A,80h           ; seg4=1
        OUT 01h
        MVI A,80h           ; seg3=1
        OUT 01h
        MVI A,00h           ; seg2=0
        OUT 01h
        MVI A,00h           ; seg1=0
        OUT 01h
        MVI A,80h           ; seg0=1
        OUT 01h
        MVI A,80h           ; dig3=1
        OUT 01h
        MVI A,80h           ; dig2=1
        OUT 01h
        MVI A,00h           ; dig1=0
        OUT 01h
        MVI A,80h           ; dig0=1
        OUT 01h

; ---------- цифра 2: маркер 0, seg=A4h (10100100), dig=1011 ----------
        MVI A,00h
        OUT 01h
        MVI A,80h           ; seg7=1
        OUT 01h
        MVI A,00h           ; seg6=0
        OUT 01h
        MVI A,80h           ; seg5=1
        OUT 01h
        MVI A,00h           ; seg4=0
        OUT 01h
        MVI A,00h           ; seg3=0
        OUT 01h
        MVI A,80h           ; seg2=1
        OUT 01h
        MVI A,00h           ; seg1=0
        OUT 01h
        MVI A,00h           ; seg0=0
        OUT 01h
        MVI A,80h           ; dig3=1
        OUT 01h
        MVI A,00h           ; dig2=0
        OUT 01h
        MVI A,80h           ; dig1=1
        OUT 01h
        MVI A,80h           ; dig0=1
        OUT 01h

; ---------- цифра 3: маркер 0, seg=B0h (10110000), dig=0111 ----------
        MVI A,00h
        OUT 01h
        MVI A,80h           ; seg7=1
        OUT 01h
        MVI A,00h           ; seg6=0
        OUT 01h
        MVI A,80h           ; seg5=1
        OUT 01h
        MVI A,80h           ; seg4=1
        OUT 01h
        MVI A,00h           ; seg3=0
        OUT 01h
        MVI A,00h           ; seg2=0
        OUT 01h
        MVI A,00h           ; seg1=0
        OUT 01h
        MVI A,00h           ; seg0=0
        OUT 01h
        MVI A,00h           ; dig3=0
        OUT 01h
        MVI A,80h           ; dig2=1
        OUT 01h
        MVI A,80h           ; dig1=1
        OUT 01h
        MVI A,80h           ; dig0=1
        OUT 01h

        JMP START
