; =====================================================================
; prog_v4_clean.asm — ПРОГРАММА C: РЕКОМЕНДУЕМЫЙ протокол + скан клавиатуры
;
; На каждую цифру:
;   1) OUT 02h  — гашение (все 13 триггеров в '1');
;   2) 13 x OUT 01h — маркер '0' + seg[7:0] + dig[3:0];
;      пока биты едут по цепочке, blank_ff = старые '1' -> дисплей ТЁМНЫЙ,
;      фантомов нет; чистый кадр встаёт ровно на 13-м сдвиге;
;   3) пауза-удержание (DCR B/JNZ x24 ~ 45-50 мкс) — цифра СВЕТИТСЯ,
;      яркость = заполнение паузы (программный ШИМ);
;   4) IN 04h  — скан строк клавиатуры ПОКА горит эта цифра
;      (колонка col[d] = ~dig[d] = 1 активна в это же окно).
; Повтор для 4 цифр, затем JMP START.
;
; Плюс в САМОМ начале один IN 04h при погашенном (после сброса) дисплее:
;   ожидание 00h даже при нажатой клавише (колонки в Z, строки тянутся
;   к GND подтяжками R21-R25).
;
; Коды цифр как в prog_v4_naive.asm.
; =====================================================================

        ORG 0000h
START:  DI
        IN 04h              ; скан при погашенном дисплее -> 00h

; ---------- цифра 0: гашение, кадр (0, C0h, 1110), пауза, скан ----------
        OUT 02h
        MVI A,00h           ; маркер 0
        OUT 01h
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
        MVI B,24
PAUSE0: DCR B
        JNZ PAUSE0
        IN 04h

; ---------- цифра 1: гашение, кадр (0, F9h, 1101), пауза, скан ----------
        OUT 02h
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
        MVI B,24
PAUSE1: DCR B
        JNZ PAUSE1
        IN 04h

; ---------- цифра 2: гашение, кадр (0, A4h, 1011), пауза, скан ----------
        OUT 02h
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
        MVI B,24
PAUSE2: DCR B
        JNZ PAUSE2
        IN 04h

; ---------- цифра 3: гашение, кадр (0, B0h, 0111), пауза, скан ----------
        OUT 02h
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
        MVI B,24
PAUSE3: DCR B
        JNZ PAUSE3
        IN 04h

        JMP START
