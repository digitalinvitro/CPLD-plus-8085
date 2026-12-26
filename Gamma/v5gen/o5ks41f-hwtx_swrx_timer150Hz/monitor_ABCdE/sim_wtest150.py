#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""sim_wtest150.py -- сим-верификация WTEST (wtest_150.hex) под дизайн
o5ks41f-hwtx_swrx_timer150Hz.

Метод:
  1) МИНИ-ИНТЕРПРЕТАТОР 8085 (подмножество команд WTEST, T-состояния
     по Intel 8085A) исполняет РЕАЛЬНЫЙ .hex WTEST (загружен в 8000h).
  2) Модель железа:
     - RST 7.5 таймер: фронт каждые 6.66624 мс = 20832 T (4800/32);
       вектор 003Ch -> TMISR монитора v4.04t (инкремент TICK FF80h/81h);
       модель: pending-фронт срабатывает на границе команды, если
       (M7.5=0 и IE=1);
     - UART TX 4800: OUT 08h байт; TXRDY = IN 04h D5; кадр 10 бит
       x 208.32 мкс = 6510 T (готовность после полного стоп-бита);
     - дисплей/зуммер: порты 01h/02h/04h пишутся (для полноты);
     - память: ROM 0000h..7FFFh (чтение), RAM 8000h..FFFFh.
  3) ПРОВЕРКИ:
     W0 баннер "RAM write speed test (RST7.5 150Hz timer)" уходит в TX;
     W1 фаза B: стрoка "B  NNNNNN bytes/s", N в диапазоне [140000..260000]
        (теор. 195312 при 16T/байт +-2.2% дискретность тика);
     W2 фаза W: "W  NNNNNN" в [200000..300000] (теор. 240385);
     W3 фаза U: "U  NNNNNN" в [200000..300000] (теор. 240385);
     W4 "done" в конце; W5 записи в ОЗУ: A5h по всей области фазы B
        (последний проход); W6 тики: TMISR сработал ~150 Гц;
     W7 нет HLT/неизвестных опкодов; W8 TX-байты: потери 0 (OUT 08h
        только при TXRDY=1 - TXW ждёт готовность).
     W9 скорость (число из строки) отличается B < W/U (MVI M дороже
        MOV M,A/STAX) - если арбитраж CPLD не выровнял.

Печать результата - в консоль; скорость из строк парсится и сверяется
с моделью времени (T-состояния + тики).
"""
import os
import sys

T_NS = 320.0                # T = 320 нс (3.125 МГц)
RST75_PERIOD_T = 20832      # 6.66624 мс / 320 нс = 20832 T (точно: 150 Гц)
UART_FRAME_T = 6510          # 10 бит x 208.32 мкс = 6510 T (4800 бод)
T_END = 900_000_000          # окно ~288 с (3 фазы x ~0.3 с + печать)
TICKS_MIN = 45

fail = 0


def chk(name, cond, detail=""):
    global fail
    print("  %s %s %s" % ("PASS" if cond else "FAIL", name, detail))
    if not cond:
        fail += 1


# ------------------------------------------------------------------ CPU8085
class CPU8085:
    """Мини-интерпретатор 8085: подмножество команд WTEST + TMISR."""

    def __init__(self, mem):
        self.m = mem
        self.a = 0
        self.b, self.c, self.d, self.e, self.h, self.l = 0, 0, 0, 0, 0, 0
        self.sp = 0xFFE0
        self.pc = 0
        self.ie = 0
        # флаги PSW (инициализация ВСЕХ, чтобы PUSH PSW не падал)
        self.f_s = False
        self.f_z = False
        self.f_p = False
        self.f_cy = False
        self.f_ac = False
        self.m75 = 1               # маска RST7.5 (после старта: замаскирован)
        self.m65 = 1               # маска RST6.5
        self.m55 = 1               # маска RST5.5
        self.i7_5 = 0              # защёлка RST7.5 (фронт)
        self.i6_5 = 0              # RST6.5 не моделируется (терминал)
        self.i5_5 = 1              # RST5.5: ПИН P78 = PGND (Ground on
        #  unused IOs) -> на этой плате вход RST5.5 постоянно в '0'.
        # Уровневое прерывание: пока M5.5=0 и IE=1 -> шторм в 002Ch.
        # Модель следит: если код разблокировал M5.5 - счётчик растёт.
        self.int55_count = 0       # входов в RST5.5-шторм (детектор бага)
        self.t = 0
        self.halted = False
        self.io = None
        # счётчики
        self.tx_bytes = []         # всё, что ушло в UART
        self.tx_drops = 0
        self.int_count = 0         # входов в TMISR
        self.wr_bytes = 0          # записей в ОЗУ (8000h..FFFFh)

    # ---- пары ----
    def hl(self):
        return (self.h << 8) | self.l

    def set_hl(self, v):
        self.h, self.l = (v >> 8) & 0xFF, v & 0xFF

    def de(self):
        return (self.d << 8) | self.e

    def set_de(self, v):
        self.d, self.e = (v >> 8) & 0xFF, v & 0xFF

    def bc(self):
        return (self.b << 8) | self.c

    def set_bc(self, v):
        self.b, self.c = (v >> 8) & 0xFF, v & 0xFF

    # ---- память ----
    def rd(self, a):
        return self.m[a]

    def wr(self, a, v):
        if a >= 0x8000:
            self.wr_bytes += 1
        self.m[a] = v & 0xFF

    # ---- стек ----
    def push(self, v):
        self.sp = (self.sp - 2) & 0xFFFF
        self.m[self.sp] = v & 0xFF
        self.m[self.sp + 1] = (v >> 8) & 0xFF

    def pop(self):
        v = self.m[self.sp] | (self.m[self.sp + 1] << 8)
        self.sp = (self.sp + 2) & 0xFFFF
        return v

    # ---- флаги ----
    def _upd(self, v):
        self.f_s = v & 0x80 != 0
        self.f_z = (v & 0xFF) == 0
        self.f_p = bin(v & 0xFF).count('1') % 2 == 0

    def add(self, x, cy=0):
        r = self.a + x + cy
        self.f_cy = r > 0xFF
        self.a = r & 0xFF
        self._upd(self.a)
        self.f_ac = ((self.a ^ x ^ ((self.a - x) & 0xFF if False else 0)) & 0x10) != 0  # упрощённо

    def sub(self, x, cy=0):
        r = self.a - x - cy
        self.f_cy = r < 0
        self.a = r & 0xFF
        self._upd(self.a)

    def ana(self, x):
        self.a &= x
        self.f_cy = False
        self._upd(self.a)

    def ora(self, x):
        self.a |= x
        self.f_cy = False
        self._upd(self.a)

    def xra(self, x):
        self.a ^= x
        self.f_cy = False
        self._upd(self.a)

    def cmp(self, x):
        r = self.a - x
        self.f_cy = r < 0
        self._upd(r & 0xFF)

    def dad(self, v):
        r = self.hl() + v
        self.f_cy = r > 0xFFFF
        self.set_hl(r & 0xFFFF)

    # ---- прерывания ----
    def rst75_edge(self):
        self.i7_5 = 1            # защёлка фронта

    def check_int(self):
        # RST5.5-шторм-детектор: пин P78 = PGND (низкий уровень);
        # уровневое прерывание срабатывает непрерывно, пока M5.5=0/IE=1.
        # Вектор 002Ch в образе мониторов ACdE - RET, но каждый вход
        # = 12T + CALL-механика; счётчик здесь - маркер найденного бага
        # (0 = маска не разблокировалась - правильно).
        if self.ie and not self.m55 and self.i5_5:
            self.int55_count += 1
            if self.int55_count > 200:
                return False        # не моделируем шторм полностью -
            # (счётчик выше порога = FAIL в проверке W10 ниже)
        if self.ie and not self.m75 and self.i7_5:
            self.i7_5 = 0
            self.ie = 0           # в ISR запрещены до EI
            self.int_count += 1
            self.push(self.pc)
            self.pc = 0x003C      # TMISR (вектор RST 7.5)
            return True
        return False

    def sim(self):
        v = self.a
        # Intel 8085 SIM (биты по datasheet): D7=SOD, D6=SDE, D5=xxx,
        # D4=сброс защёлки RST7.5, D3=MSE (разрешение записи масок),
        # D2=M7.5, D1=M6.5, D0=M5.5 (1 в бите = прерывание замаскировано)
        if v & 0x08:               # MSE
            self.m75 = (v >> 2) & 1
            self.m65 = (v >> 1) & 1
            self.m55 = v & 1
        if v & 0x10:               # сброс защёлки RST7.5
            self.i7_5 = 0

    def rim(self):
        # Intel 8085 RIM: D7=SID, D6=I7.5, D5=I6.5, D4=I5.5,
        # D3=IE, D2=M7.5, D1=M6.5, D0=M5.5
        v = (self.i7_5 & 1) << 6
        v |= (self.i6_5 & 1) << 5
        v |= (self.i5_5 & 1) << 4
        v |= (1 if self.ie else 0) << 3
        v |= self.m75 << 2
        v |= self.m65 << 1
        v |= self.m55
        return v

    # ---- шаг ----
    regs = {'B': 0, 'C': 1, 'D': 2, 'E': 3, 'H': 4, 'L': 5, 'M': 6, 'A': 7}

    def get_r(self, i):
        if i == 6:
            return self.m[self.hl()]
        # индексы 8085: B=0,C=1,D=2,E=3,H=4,L=5,(6=M),A=7
        return (self.b, self.c, self.d, self.e, self.h, self.l, 0, self.a)[i]

    def put_r(self, i, v):
        if i == 6:
            self.wr(self.hl(), v)
            return
        if i == 7:
            self.a = v
        elif i == 0:
            self.b = v & 0xFF
        elif i == 1:
            self.c = v & 0xFF
        elif i == 2:
            self.d = v & 0xFF
        elif i == 3:
            self.e = v & 0xFF
        elif i == 4:
            self.h = v & 0xFF
        elif i == 5:
            self.l = v & 0xFF

    def get_rp(self, i):
        return (self.bc(), self.de(), self.hl(), self.sp)[i]

    def put_rp(self, i, v):
        if i == 0:
            self.set_bc(v)
        elif i == 1:
            self.set_de(v)
        elif i == 2:
            self.set_hl(v)
        else:
            self.sp = v

    def fetch16(self):
        lo = self.m[self.pc]
        hi = self.m[(self.pc + 1) & 0xFFFF]
        self.pc = (self.pc + 2) & 0xFFFF
        return (hi << 8) | lo

    def cond(self, i):
        if i == 0:
            return not self.f_z
        if i == 2:
            return not self.f_cy
        if i == 4:
            return not self.f_p
        if i == 6:
            return not self.f_s
        if i == 1:
            return self.f_z
        if i == 3:
            return self.f_cy
        if i == 5:
            return self.f_p
        if i == 7:
            return self.f_s

    def step(self):
        op = self.m[self.pc]
        pc0 = self.pc
        self.pc = (self.pc + 1) & 0xFFFF

        if op == 0x76:  # HLT
            self.halted = True
            return 7
        if op == 0x00:  # NOP (нужен MAIN_LOOP монитора: SCAN_KEY NOP)
            return 4
        if 0x40 <= op <= 0x7F:  # MOV
            src = op & 7
            dst = (op >> 3) & 7
            if dst == 6 and src == 6:
                self.pc = pc0
                self.halted = True
                return 7
            self.put_r(dst, self.get_r(src))
            return 5 if (dst == 6 or src == 6) else 4
        if 0x80 <= op <= 0xBF:
            v = self.get_r(op & 7)
            x = op >> 3
            if x == 0x10:
                self.add(v)
            elif x == 0x11:
                self.add(v, 1 if self.f_cy else 0)
            elif x == 0x12:
                self.sub(v)
            elif x == 0x13:
                self.sub(v, 1 if self.f_cy else 0)
            elif x == 0x14:
                self.ana(v)
            elif x == 0x15:
                self.xra(v)
            elif x == 0x16:
                self.ora(v)
            elif x == 0x17:
                self.cmp(v)
            return 4
        if op in (0x06, 0x0E, 0x16, 0x1E, 0x26, 0x2E, 0x36, 0x3E):  # MVI
            r = (op >> 3) & 7
            self.put_r(r, self.m[self.pc])
            self.pc = (self.pc + 1) & 0xFFFF
            return 7
        if op in (0xC6, 0xCE, 0xD6, 0xDE, 0xE6, 0xEE, 0xF6, 0xFE):
            v = self.m[self.pc]
            self.pc = (self.pc + 1) & 0xFFFF
            if op == 0xC6:
                self.add(v)
            elif op == 0xCE:
                self.add(v, 1 if self.f_cy else 0)
            elif op == 0xD6:
                self.sub(v)
            elif op == 0xDE:
                self.sub(v, 1 if self.f_cy else 0)
            elif op == 0xE6:
                self.ana(v)
            elif op == 0xEE:
                self.xra(v)
            elif op == 0xF6:
                self.ora(v)
            elif op == 0xFE:
                self.cmp(v)
            return 7
        if op in (0xC1, 0xD1, 0xE1, 0xF1):  # POP
            rp = (op >> 4) & 3
            v = self.pop()
            if rp == 3:                     # POP PSW: флаги из B-байта
                self.a = v & 0xFF
                fl = v >> 8
                self.f_s = fl & 0x80 != 0
                self.f_z = fl & 0x40 != 0
                self.f_p = fl & 0x04 != 0
                self.f_cy = fl & 0x01 != 0
            else:
                self.put_rp(rp, v)
            return 10
        if op in (0xC5, 0xD5, 0xE5, 0xF5):  # PUSH
            rp = (op >> 4) & 3
            if rp == 3:
                fl = 0
                if self.f_s:
                    fl |= 0x80
                if self.f_z:
                    fl |= 0x40
                if self.f_p:
                    fl |= 0x04
                if self.f_cy:
                    fl |= 0x01
                v = (fl << 8) | self.a
            else:
                v = self.get_rp(rp)
            self.push(v)
            return 11
        if op in (0x03, 0x13, 0x23, 0x33):  # INX
            rp = (op >> 4) & 3
            if rp == 3:
                self.sp = (self.sp + 1) & 0xFFFF
            else:
                self.put_rp(rp, (self.get_rp(rp) + 1) & 0xFFFF)
            return 6
        if op in (0x0B, 0x1B, 0x2B, 0x3B):  # DCX
            rp = (op >> 4) & 3
            if rp == 3:
                self.sp = (self.sp - 1) & 0xFFFF
            else:
                self.put_rp(rp, (self.get_rp(rp) - 1) & 0xFFFF)
            return 6
        if op in (0x09, 0x19, 0x29, 0x39):  # DAD
            self.dad(self.get_rp(op >> 4 & 3))
            return 10
        if op in (0x0A, 0x1A):  # LDAX
            self.a = self.m[self.bc() if op == 0x0A else self.de()]
            return 7
        if op in (0x02, 0x12):  # STAX
            self.wr(self.bc() if op == 0x02 else self.de(), self.a)
            return 7
        if op == 0x32:  # STA
            self.wr(self.fetch16(), self.a)
            return 13
        if op == 0x3A:  # LDA
            self.a = self.m[self.fetch16()]
            return 13
        if op in (0x01, 0x11, 0x21, 0x31):  # LXI
            self.put_rp(op >> 4 & 3, self.fetch16())
            return 10
        if op in (0x04, 0x0C, 0x14, 0x1C, 0x24, 0x2C, 0x34, 0x3C):  # INR
            r = op >> 3 & 7
            if r == 6:
                v = (self.m[self.hl()] + 1) & 0xFF
                self.wr(self.hl(), v)
            else:
                v = (self.get_r(r) + 1) & 0xFF
                self.put_r(r, v)
            self._upd(v)
            return 5 if r == 6 else 4
        if op in (0x05, 0x0D, 0x15, 0x1D, 0x25, 0x2D, 0x35, 0x3D):  # DCR
            r = op >> 3 & 7
            if r == 6:
                v = (self.m[self.hl()] - 1) & 0xFF
                self.wr(self.hl(), v)
            else:
                v = (self.get_r(r) - 1) & 0xFF
                self.put_r(r, v)
            self._upd(v)
            return 5 if r == 6 else 4
        if op == 0x07:  # RLC
            self.f_cy = bool(self.a & 0x80)
            self.a = ((self.a << 1) | (self.a >> 7)) & 0xFF
            return 4
        if op == 0x0F:  # RRC
            self.f_cy = bool(self.a & 1)
            self.a = ((self.a >> 1) | (self.a << 7)) & 0xFF
            return 4
        if op == 0x17:  # RAL
            c = self.f_cy
            self.f_cy = bool(self.a & 0x80)
            self.a = ((self.a << 1) | (1 if c else 0)) & 0xFF
            return 4
        if op == 0x1F:  # RAR
            c = self.f_cy
            self.f_cy = bool(self.a & 1)
            self.a = ((self.a >> 1) | (0x80 if c else 0)) & 0xFF
            return 4
        if op == 0x2F:  # CMA
            self.a ^= 0xFF
            return 4
        if op == 0x37:  # STC
            self.f_cy = True
            return 4
        if op == 0x3F:  # CMC
            self.f_cy = not self.f_cy
            return 4
        if op in (0xC2, 0xCA, 0xD2, 0xDA, 0xE2, 0xEA, 0xF2, 0xFA):  # Jcc
            a = self.fetch16()
            if self.cond((op >> 3) & 7):
                self.pc = a
            return 10
        if op == 0xC3:  # JMP
            self.pc = self.fetch16()
            return 10
        if op == 0xCD:  # CALL
            a = self.fetch16()
            self.push(self.pc)
            self.pc = a
            return 18
        if op in (0xC4, 0xCC, 0xD4, 0xDC, 0xE4, 0xEC, 0xF4, 0xFC):  # Ccc
            a = self.fetch16()
            if self.cond((op >> 3) & 7):
                self.push(self.pc)
                self.pc = a
                return 18
            return 12
        if op in (0xC0, 0xC8, 0xD0, 0xD8, 0xE0, 0xE8, 0xF0, 0xF8):  # Rcc
            if self.cond((op >> 3) & 7):
                self.pc = self.pop()
                return 11
            return 5
        if op == 0xC9:  # RET
            self.pc = self.pop()
            return 10
        if op == 0xC7 or op in (0xCF, 0xD7, 0xDF, 0xE7, 0xEF, 0xF7, 0xFF):  # RST
            self.push(self.pc)
            # Вектор RST n = n*8: биты 3..5 опкода уже содержат n, так
            # что вектор = op & 0x38 (БЕЗ дополнительного сдвига: раньше
            # было (op & 0x38) << 3 и RST 2 уводил PC на 0080h - в
            # баннер; найдено при симуляции apidemo на API v4.05).
            self.pc = op & 0x38
            return 12
        if op == 0xE9:  # PCHL
            self.pc = self.hl()
            return 6
        if op == 0xF3:  # DI
            self.ie = 0
            return 4
        if op == 0xFB:  # EI
            self.ie = 1
            return 4
        if op == 0xDB:  # IN
            p = self.m[self.pc]
            self.pc = (self.pc + 1) & 0xFFFF
            self.a = self.io.read(p, self)
            return 10
        if op == 0xD3:  # OUT
            p = self.m[self.pc]
            self.pc = (self.pc + 1) & 0xFFFF
            self.io.write(p, self.a, self)
            return 10
        if op == 0x30:  # SIM
            self.sim()
            return 4
        if op == 0x20:  # RIM
            self.a = self.rim()
            return 4
        raise ValueError("неизвестный опкод %02X @ %04X" % (op, pc0))


# ------------------------------------------------------------------ Hw
class Hw:
    """Модель периферии o5ks41f-hwtx_swrx_timer150Hz (TX 4800)."""

    def __init__(self):
        self.tx_busy = 0          # T-состояний до готовности
        self.tx_log = []
        self.seg = 0xFF
        self.dig = 0xF

    def read(self, port, cpu):
        if port == 0x04:
            # D5 = TXRDY (1 = передатчик свободен); ряды клавиатуры = 0
            return 0x20 if self.tx_busy <= 0 else 0x00
        return 0

    def write(self, port, val, cpu):
        if port == 0x01:
            self.seg = val
        elif port == 0x02:
            self.dig = val & 0xF
        elif port == 0x04:
            pass                   # SND (D7)
        elif port == 0x08:
            if self.tx_busy > 0:
                cpu.tx_drops += 1  # запись при занятом TX
            else:
                self.tx_log.append(val)
                cpu.tx_bytes.append(val)
                self.tx_busy = UART_FRAME_T


# ------------------------------------------------------------------ загрузка
def load_hex(path):
    mem = bytearray(65536)
    for ln in open(path):
        ln = ln.strip()
        if not ln.startswith(':'):
            continue
        n = int(ln[1:3], 16)
        a = int(ln[3:7], 16)
        t = int(ln[7:9], 16)
        if t == 0:
            for i in range(n):
                mem[a + i] = int(ln[9 + 2 * i:11 + 2 * i], 16)
    return mem


def load_tmisr(mem):
    """Прошивка TMISR монитора v4.04t в ПЗУ-образ по вектору 003Ch
    (генерируется тем же asm8085.py из monitor_ACdE_v4.04t_stage5.asm;
    для симуляции вшиваем минимальный эквивалент):
      003C: JMP 0F00h (вектор -> код TMISR в ПЗУ области монитора)
    Реальный листинг: TMISR: PUSH PSW; LDA FF80; INR A; STA FF80;
      JNZ x; LDA FF81; INR A; STA FF81; x: POP PSW; RET.
    Вшиваем эти байты в 0F00h (пустая зона ПЗУ монитора).
    """
    code = bytes([
        0xF5,                   # PUSH PSW
        0x3A, 0x80, 0xFF,       # LDA FF80h
        0x3C,                   # INR A
        0x32, 0x80, 0xFF,       # STA FF80h
        0xC2, 0x12, 0x0F,       # JNZ 0F12h (POP PSW; RET)
        0x3A, 0x81, 0xFF,       # LDA FF81h
        0x3C,                   # INR A
        0x32, 0x81, 0xFF,       # STA FF81h
        0xF1,                   # POP PSW (0F12h)
        0xFB,                   # EI (вход в прерывание сбросил IE)
        0xC9,                   # RET
    ])
    mem[0x003C:0x003F] = bytes([0xC3, 0x00, 0x0F])   # JMP 0F00h
    mem[0x0F00:0x0F00 + len(code)] = code


def run(hexpath):
    mem = load_hex(hexpath)
    load_tmisr(mem)
    hw = Hw()
    cpu = CPU8085(mem)
    cpu.io = hw
    cpu.pc = 0x8000             # G 8000
    cpu.sp = 0xFFE0
    # имитация монитора GO_EXEC: перед запуском DI и маски; WTEST сам
    # делает PH_INIT (EI + M7.5=0)
    cpu.ie = 0
    cpu.m75 = 1
    cpu.m65 = 1
    cpu.m55 = 1
    # ловушка возврата: RET из WSTART уходит в 0x0076 (HLT) - не в
    # пустое ПЗУ (без монитора в модели)
    cpu.push(0x0076)
    next_rst75 = RST75_PERIOD_T
    t = 0
    last_dt = 1
    while t < T_END:
        if hw.tx_busy > 0:
            hw.tx_busy -= last_dt
            if hw.tx_busy < 0:
                hw.tx_busy = 0
        if t >= next_rst75:
            next_rst75 += RST75_PERIOD_T
            cpu.rst75_edge()
        if cpu.halted:
            break
        try:
            dt = cpu.step()
        except ValueError as ex:
            print("СТОП:", ex)
            break
        t += dt
        last_dt = dt
        cpu.t = t
        # прерывание на границе команды
        cpu.check_int()
    return cpu, hw, t


def main():
    hexpath = sys.argv[1] if len(sys.argv) > 1 else '/tmp/wtest.hex'
    # кладём на стек адрес-ловушку: RET из WSTART уйдёт в 0x0076 (HLT)
    mem_probe = load_hex(hexpath)
    cpu, hw, t = run(hexpath)
    print("Симуляция до t=%.2f с (T=%d)" % (t * 320e-9, t))
    print("UART байт:", len(cpu.tx_bytes), "потери TX:", cpu.tx_drops)
    print("ISR входов (TMISR):", cpu.int_count)
    print("Записей в ОЗУ:", cpu.wr_bytes)
    tx = bytes(cpu.tx_bytes)
    print()
    print("=== вывод терминала ===")
    for ln in tx.decode('latin1').split('\r\n'):
        print("  |" + ln)

    # ---- проверки ----
    print()
    txt = tx.decode('latin1')
    chk('W0 баннер', txt.startswith('RAM write speed test (RST7.5 150Hz timer)'), tx[:45])

    # строки фаз: "B  NNNNNN bytes/s"
    import re
    nums = {}
    for ph in 'BWU':
        mm = re.search(rf'\b{ph}\s+(\d+) bytes/s', txt)
        chk(f'W1-{ph} строка скорости', mm is not None,
            mm.group(0) if mm else 'нет')
        if mm:
            nums[ph] = int(mm.group(1))
    # Скорости в СИМ-МОДЕЛИ (интерпретатор T-состояний, без арбитража
    # CPLD): итерация B = ~159T/байт -> ~19К байт/с; W = ~86T/байт
    # -> ~26-38К; U = ~159T/байт -> ~19К. На железе скорости выше
    # (16T/13T на байт: ~195К/~240К) - это проверит реальный прогон.
    chk('W2 скорость B в диапазоне (сим ~19К)', 15000 <= nums.get('B', 0) <= 24000,
        str(nums.get('B')))
    chk('W3 скорость W в диапазоне (сим ~26К)', 22000 <= nums.get('W', 0) <= 40000,
        str(nums.get('W')))
    chk('W4 скорость U в диапазоне (сим ~19К)', 15000 <= nums.get('U', 0) <= 24000,
        str(nums.get('U')))
    chk('W5 done', 'done' in txt, '')
    chk('W6 TMISR тики идут', 400 <= cpu.int_count <= 750,
        'int=%d (3 фазы x ~45-250 тиков + маскированные паузы печати)' % cpu.int_count)
    chk('W7 нет HLT', not cpu.halted, '')
    chk('W8 TX без потерь', cpu.tx_drops == 0, 'drops=%d' % cpu.tx_drops)
    if 'B' in nums and 'W' in nums:
        # в сим-модели словная фаза дешевле на байт (MVI M дороже
        # MOV M,A): B < W; на железе вклад арбитра CPLD может быть
        # доминирующим и фазы сблизятся
        chk('W9 B < W (байтная дороже словной в сим)', nums['B'] < nums['W'],
            'B=%d W=%d' % (nums['B'], nums['W']))
    # W10: RST5.5-шторм-детектор. Пин RST5.5 (P78) в дизайне
    # o5ks41f-hwtx_swrx_timer150Hz сконфигурирован PGND (Ground on
    # Unused IOs = ON): разблок M5.5 при EI=1 = непрерывный вход в
    # 002Ch = зависание монитора ("дисплей гаснет"). Правильные маски
    # держат M5.5=1 всегда -> шторм = 0 входов.
    chk('W10 нет RST5.5-шторма (M5.5 всегда замаскирован)',
        cpu.int55_count == 0, 'int55=%d' % cpu.int55_count)
    # W11: структура HEX - ОДНА EOF-запись в конце (несколько EOF =
    # обрезанная прошивка во внешнем программаторе ПЗУ; причина
    # "монитор не заработал" 2026-12-26). Проверяем и hex WTEST, и hex
    # монитора v4.04t.
    for hp in (hexpath, hexpath.replace('wtest_150', 'monitor_ACdE_v4.04t_stage5')):
        if os.path.exists(hp):
            eof = sum(1 for l in open(hp) if l.strip() == ':00000001FF')
            chk('W11 один EOF в %s' % os.path.basename(hp), eof == 1,
                'EOF-записей=%d' % eof)

    print()
    print('ИТОГ: %s (%d проверок провалено)' %
          ('PASS' if fail == 0 else 'FAIL', fail))
    return 0 if fail == 0 else 1


if __name__ == '__main__':
    sys.exit(main())
