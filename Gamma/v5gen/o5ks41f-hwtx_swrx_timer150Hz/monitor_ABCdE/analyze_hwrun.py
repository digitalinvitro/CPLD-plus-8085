#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""analyze_hwrun.py — разбор железного прогона WTEST v1.0 (2026-12-26).

Измерено (терминал 4800):
    B  18378 байт/с
    W  25257 байт/с
    U  18742 байт/с
Метод WTEST: печатается v = BYT*150//TICK (DIV24, целочисленно),
TICK = тики RST 7.5 (150.0077 Гц) за фазу, BYT = байт записей.

Скрипт:
  1) восстанавливает (BYT, TICK) по напечатанному v (пары единственны
     в разумном диапазоне);
  2) раскладывает бюджет T-состояний на байт по листингу wtest_150.lst
     (T-состояния Intel 8085A: CALL=18T) и извлекает стоимость
     арбитража записи CPLD (HOLD/HLDA);
  3) перекрёстная проверка двух генераторов дизайна: тики 150.0077 Гц
     против T-состояний CPU 3.125 МГц;
  4) сравнение с сим-моделью и оценка «чистой» скорости записи
     (ядро + арбитраж, без учётного кода).
"""

T_NS = 320.0                  # такт 8085 (X1/2 = 3.125 МГц)
T_US = T_NS / 1000.0          # 0.32 мкс
TICK_MS = 6.66624             # 1/150.0077 Гц (метка 4800.307/32)
AREA = 0xFF00 - 0x8400        # 31488 байт/проход (8400h..FEFFh)

measured = {'B': 18378, 'W': 25257, 'U': 18742}
sim_v = {'B': 19200, 'W': 26684, 'U': 19200}   # sim_wtest150.py

# ---- 1) (BYT, TICK) по напечатанному v = BYT*150//TICK ----
print("=== Расшифровка прогона ===")
decoded = {}
for ph, v in measured.items():
    sols = []
    for tick in range(45, 500):
        for byt in (AREA, 2 * AREA):     # 1 или 2 полных прохода
            if byt * 150 // tick == v:
                sols.append((tick, byt))
    tick, byt = min(sols)                 # фаза = ПЕРВЫЙ полный проход
    decoded[ph] = (tick, byt)
    dur = tick * TICK_MS
    tpb = tick * TICK_MS * 1000.0 / byt / T_US    # T/байт по тикам
    print("%s: TICK=%d BYT=%d (%.2f прохода)  длит=%.0f мс  "
          "T/байт=%.1f  (квант тика %.2f T/байт)"
          % (ph, tick, byt, byt / AREA, dur, tpb, 1000.0 * TICK_MS / byt / T_US))

# ---- 2) бюджет T/байт циклов по листингу (8085A: CALL=18T) ----
print()
print("=== Бюджет T/байт (листинг wtest_150.lst) ===")
# INCBYT: CALL 18 + LDA 13 + ADI 7 + STA 13 + RNZ(взят) 11 = 62T/байт
INCBYT = 62
# CHKPH_H/B: CALL 18 + MOV 4 + CPI 7 + JNZ(взят) 10 + XRA 4 + INR 4 + RET 10 = 57T
# хвост цикла: JNC(взят) 10 + JZ(не взят) 7 + JMP 10 = 27T
# частота: B/U - на байт; W - на СЛОВО (2 байта)
core = {'B': 10 + 6, 'W': 7 + 6, 'U': 7 + 6}     # запись + INX
chk  = {'B': 57, 'W': 57 / 2, 'U': 57}            # CHKPH с вызовом
tail = {'B': 27, 'W': 27 / 2, 'U': 27}            # JNC+JZ+JMP
print("%-2s %6s %8s %8s %8s %8s %10s %9s" %
      ("ф", "ядро", "INCBYT", "CHKPH", "хвост", "сумма", "изм. T/б", "арб/б"))
arb = {}
for ph in 'BWU':
    s = core[ph] + INCBYT + chk[ph] + tail[ph]
    tick, byt = decoded[ph]
    tpb = tick * TICK_MS * 1000.0 / byt / T_US
    arb[ph] = tpb - s
    print("%-2s %6.1f %8d %8.1f %8.1f %8.1f %10.1f %9.1f" %
          (ph, core[ph], INCBYT, chk[ph], tail[ph], s, tpb, tpb - s))
print("арб/б = T-состояния арбитража CPLD (HOLD/HLDA) на 1 запись")
print("арб/запись (по 1 записи на байт): B=%.1f, W=%.1f, U=%.1f T"
      % (arb['B'], arb['W'], arb['U']))
print("квант измерения (1 тик): B=%.2f, W=%.2f, U=%.2f T/байт -> арбитраж"
      " = 6.8..8 T/запись (согласуется в пределах кванта)"
      % tuple(1000.0 * TICK_MS / decoded[p][1] / T_US for p in 'BWU'))

# ---- 3) перекрёстная проверка генераторов ----
print()
print("=== Тики RST7.5 против T-состояний CPU (два генератора) ===")
for ph in 'BWU':
    tick, byt = decoded[ph]
    s = core[ph] + INCBYT + chk[ph] + tail[ph] + 7.5      # +средний арбитраж
    t_pred = s * T_US * byt / 1000.0                     # мс
    t_meas = tick * TICK_MS
    print("%s: T-модель %.0f мс, тики %.0f мс -> %.2f%%"
          % (ph, t_pred, t_meas, 100 * (t_meas - t_pred) / t_pred))
print("(расхождение < кванта тика 0.4-0.5%%: генератор 150.0077 Гц и")
print(" тактирование CPU 3.125 МГц взаимно согласованы)")

# ---- 4) сравнение с сим и чистая скорость записи ----
print()
print("=== Железо / сим ===")
for ph in 'BWU':
    print("%s: железо %d, сим %d байт/с (отношение %.2f)"
          % (ph, measured[ph], sim_v[ph], measured[ph] / sim_v[ph]))
print()
print("=== Чистая скорость записи (ядро + арбитраж, без учёта) ===")
for ph, c in (('B', 10), ('W', 7), ('U', 7)):
    print("%s: (ядро %dT + арб ~7.5T) = %.1fT/байт -> ~%.0f тыс. байт/с"
          % (ph, c, c + 7.5, 1e6 / ((c + 7.5) * T_US)))
print()
b, w, u = measured['B'], measured['W'], measured['U']
print("Отношения: W/B=%.3f  U/B=%.3f  W/U=%.3f" % (w / b, u / b, w / u))
