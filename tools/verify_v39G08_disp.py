#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Верификация test_v39G08_disp против точной семантики DISP_PIPELINE v39G08.

Модель 1-в-1 с RTL (top_txuart_por6_v39G08_utf8.v, module DISP_PIPELINE):
  r_seg_n <= {r_seg_n[5:0], A4}            при OUT 01h (io_sh_seg = wr & A0)
  r_dig   <= {~r_dig[0], ~r_dig[3], r_dig[2], r_dig[1]}   при OUT 02h
  r_col   <= {~r_col[0], ~r_col[3], r_col[2], r_col[1]}
  seg[6:0] = ~r_seg_n[6:0] (пин=0 - сегмент горит, LD1 CA56: общий анод)
  dig_out = {~r_dig[3], r_dig[2:0]}       (разряд зажигается пином=0 через
                                           PNP КТ502А - SCHEMATIC.md)
Обход: 0000->1100->1010->1001->0000 => пины 1000->0100->0010->0001: в каждой
фазе 3 разряда включены (пин 0), 1 выключен; ТЁМНЫЙ разряд ходит 3->2->1->0.
Сегментная цепочка ОБЩАЯ: все включённые разряды показывают один глиф.
После сброса: r_seg_n=0 -> дисплей погашен.
"""
import sys

SEGS = 'abcdefg'

class Disp:
    def __init__(self):
        self.r_seg_n = 0          # 7 бит
        self.r_dig   = 0b0000
        self.r_col   = 0b0000

    def out(self, port, data):
        if port == 0x01:                    # io_sh_seg = wr & A0
            self.r_seg_n = ((self.r_seg_n << 1) | (1 if (data >> 4) & 1 else 0)) & 0x7F
        elif port == 0x02:                  # io_sh_dig = wr & A1
            d = self.r_dig
            self.r_dig = ((0 if (d & 1) else 1) << 3 | (0 if (d & 8) else 1) << 2
                          | ((d >> 2) & 1) << 1 | ((d >> 1) & 1))
            c = self.r_col
            self.r_col = ((0 if (c & 1) else 1) << 3 | (0 if (c & 8) else 1) << 2
                          | ((c >> 2) & 1) << 1 | ((c >> 1) & 1))

    def seg_pins(self):                     # seg[6:0] = ~r_seg_n (пин 0 = горит)
        return (~self.r_seg_n) & 0x7F

    def lit_segs(self):
        return ''.join(SEGS[i] for i in range(7) if not (self.seg_pins() >> i) & 1) or '-'

    def dig_pins(self):                     # {~r3, r2, r1, r0}: бит i = пин разряда i
        return (~self.r_dig & 8) | (self.r_dig & 7)

    def dark_digit(self):                   # разряды с пином 1 (выключены, PNP закрыт)
        p = self.dig_pins()
        return [i for i in range(4) if (p >> i) & 1]

    def col_pins(self):
        return (~self.r_col & 8) | (self.r_col & 7)


GLYPH_8   = 0x7F
GLYPHS_09 = [0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07, 0x7F, 0x6F]
T_BAR     = [0x00, 0x01, 0x03, 0x07, 0x0F, 0x1F, 0x3F, 0x7F]

errors = 0
def check(cond, msg):
    global errors
    print(('  OK  ' if cond else '  FAIL') + ' ' + msg)
    if not cond:
        errors += 1

def glyph_str(code):
    on = [SEGS[i] for i in range(7) if (code >> i) & 1]
    return ''.join(on) if on else '(пусто)'

def load7(d, g):                            # LOAD7 прошивки: seg6 первым
    for i in range(6, -1, -1):
        d.out(0x01, 0x10 if (g >> i) & 1 else 0x00)

def walk(d, n=1):                           # n шагов OUT 02h
    for _ in range(n):
        d.out(0x02, 0)

print('=== Модель DISP_PIPELINE v39G08: после сброса ===')
d = Disp()
check(d.seg_pins() == 0x7F, 'все пины сегментов = 1 (дисплей погашен)')
check(d.dark_digit() == [3], 'тёмный разряд 3 (включены 0,1,2 - фаза 0000)')
check(d.col_pins() == d.dig_pins(), 'колонки идут синхронно с разрядами')

print('=== Обход OUT 02h: тёмный разряд 3->2->1->0, цикл 4 ===')
d = Disp()
walk(d)
check(d.dark_digit() == [2], 'после 1 шага тёмный = 2')
walk(d); walk(d)
check(d.dark_digit() == [0], 'после 3 шагов тёмный = 0')
walk(d)
check(d.dark_digit() == [3], 'после 4 шагов - снова тёмный 3 (цикл 4)')

print('=== LOAD7: порядок битов seg6 первым ===')
d = Disp()
load7(d, 0x2A)                              # 0101010: горят a,c,e
check(d.seg_pins() == (~0x2A) & 0x7F, 'цепочка = глиф 2Ah (пины = инверсия), горят "%s"' % d.lit_segs())
check(d.dark_digit() == [3], 'обход не тронут (OUT 01h не двигает разряды)')

print('=== Шаг 1 прошивки: SHWM(00h, 1000 мс) - гашение ===')
d = Disp()
load7(d, 0x00); walk(d, 4)
check(d.seg_pins() == 0x7F, 'все пины сегментов 1 - дисплей тёмный (глиф "%s")' % glyph_str(0))
check(len(d.dark_digit()) == 1, 'тёмный ровно один разряд в каждой фазе')

print('=== Шаг 2: SHWM(7Fh) - "8" на включённых разрядах ===')
d = Disp()
load7(d, 0x7F); walk(d, 4)
check(d.seg_pins() == 0x00, 'все пины сегментов 0 - "8" на всех включённых разрядах')

print('=== Шаг 3: бегущий сегмент a..g ===')
d = Disp()
ok = True
for s in range(7):
    load7(d, 1 << s); walk(d, 4)
    if d.seg_pins() != (~ (1 << s)) & 0x7F:
        ok = False
    if len(d.dark_digit()) != 1:
        ok = False
check(ok, 'единственный горящий сегмент a..g по очереди; 3 разряда включены')

print('=== Шаг 4: бар 0..7 ===')
d = Disp()
ok = True
for g in T_BAR:
    load7(d, g); walk(d, 4)
    if d.seg_pins() != (~g) & 0x7F:
        ok = False
check(ok, 'бар: пины = инверсия глифа (нарастающее a..g)')

print('=== Шаг 5: цифры 0-9 ===')
d = Disp()
ok = True
for g in GLYPHS_09:
    load7(d, g); walk(d, 4)
    if d.seg_pins() != (~g) & 0x7F:
        ok = False
check(ok, 'коды 0..9 (3F,06,5B,4F,66,6D,7D,07,7F,6F) -> пины = инверсия')

print('=== Шаг 6: медленный обход - тёмный шагает 3->2->1->0 ===')
d = Disp()
load7(d, GLYPH_8)
seq = []
for i in range(8):
    seq.append(d.dark_digit()[0])
    walk(d)                                  # OUT 02h + пауза 400 мс
check(seq == [3, 2, 1, 0, 3, 2, 1, 0], 'последовательность тёмных разрядов: %s' % seq)

print('=== Шаг 7: быстрый обход - за полный цикл каждый разряд выключен 1/4 ===')
d = Disp()
load7(d, GLYPH_8)
lit_cnt = [0]*4
for _ in range(40):                          # 10 полных циклов обхода
    for i in range(4):
        if not (d.dig_pins() >> i) & 1:
            lit_cnt[i] += 1
    walk(d)
check(all(c == 30 for c in lit_cnt), 'скважность каждого разряда 3/4 (%s из 40)' % lit_cnt)
check(d.seg_pins() == 0x00, 'глиф "8" сохраняется в цепочке при обходе (сегменты общие)')

print()
print('ИТОГ: %s (%d ошибок)' % ('PASS' if errors == 0 else 'FAIL', errors))
sys.exit(1 if errors else 0)
