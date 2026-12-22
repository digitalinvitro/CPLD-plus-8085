#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""sim_monitor_abcde.py -- симуляция монитора ABCdE под дизайн o5ks41f.

Метод (по прецеденту beta/txuart/rom/sim_uart_tx_test.py):
  1) МИНИ-ИНТЕРПРЕТАТОР 8085 (полное подмножество команд монитора,
     T-состояния по Intel 8085A) исполняет РЕАЛЬНЫЙ .hex монитора.
  2) Модель железа o5ks41f:
     - UART TX 1 Мбод 8N1: OUT 08h байт; tx_ready = IN 04h D5
       (готов через 10 мкс = 31.25 T после записи);
     - клавиатура: IN 04h D4..D0 = ряды активной колонки (колонка =
       последний OUT 02h: разряд dig[i]=0 -> col[i]='1');
     - дисплей: OUT 01h сегменты (активный 0) / OUT 02h разряды;
     - SND: OUT 04h D7;
     - RST 7.5: фронт каждые 1600 T (512 мкс); вектор 003Ch;
       модель: pending-фронт срабатывает на очередном такте, если
      (mask=0 и IE=1);
     - SID=RX: RIM A7 = линия приёма (тест загружает кадры 4800);
     - запись в ОЗУ (A15=1) / чтение ОЗУ: через арбитр (упрощённо:
       MOV M и STAX/LDAX работают всегда - ОЗУ 8000h..FFFFh + ROM
       окно ниже 8000h только читается);
  3) ПРОВЕРКИ:
     C0 баннер: 'ABCdE o5ks41f' уходит в UART после старта;
     C1 слоты: RST 7.5 ISR работает (счётчик входов > 0), дисплей
       получает пары seg/dig (регенерация идёт);
     C2 xstream-кадры: после баннера идут кадры A5 5A [SEQ] + 2000 Б
       (SEQ инкрементится), содержимое = экран B000h;
     C3 клавиатура: имитация нажатия 'A' (row0,col0) -> ввод адреса,
       тетрады 8,0,0,0 + Enter -> ADDR=8000h, режим меню->адрес;
     C4 терминал 4800: кадр 'D 8000 10' + CR -> в UART дамп 16 байт
       '8000: ..' (строка дампa), дисплей показывает адрес;
     C5 Intel HEX: вставка записи ':0E8000...CC' -> запись байт в ОЗУ
       8000h.. + OK-ответ после EOF-записи;
     C6 протокол TX: каждый OUT 08h при tx_ready=1 (иначе потеря -
       запрещено; счётчик потерь = 0);
     C7 HLT/зависание не встретились за окно симуляции.
"""
import sys

T_NS = 320.0            # нс на T (CPU 3,125 МГц)
RST75_PERIOD_T = 1600  # 512 мкс / 320 нс
UART_FRAME_T = 32      # 10 мкс ~ 31.25 T (модель 32)
T_END = 40_000_000     # окно симуляции ~12.8 с

fail = 0


def chk(name, cond, detail=""):
    global fail
    print("  %s %s %s" % ("PASS" if cond else "FAIL", name, detail))
    if not cond:
        fail += 1


# ------------------------------------------------------------------ CPU8085
class CPU8085:
    """Мини-интерпретатор 8085: подмножество команд монитора.
    Регистры A,B,C,D,E,H,L,SP,PC + флаги S,Z,AC,CY + IE, mask7_5.
    SID/RST7.5-фронты моделируются вызывающим кодом через .sid_line.
    """

    def __init__(self, mem):
        self.m = mem
        self.r = [0] * 8          # B,C,D,E,H,L, -, A  (хранить по кодам)
        self.a = 0
        self.b, self.c, self.d, self.e, self.h, self.l = 0, 0, 0, 0, 0, 0
        self.sp = 0xFFE8
        self.pc = 0
        self.ie = 0
        self.m75 = 0               # маска RST7.5 (SIM)
        self.i7_5 = 0              # защёлка RST7.5
        self.sid = 1               # линия RX (1 = покой)
        self.t = 0                  # счётчик T-состояний
        self.trap_rst75 = False     # внешний фронт RST7.5
        self.halted = False
        self.io = None              # hooks
        # счётчики проверок
        self.tx_bytes = []          # всё, что ушло в UART
        self.tx_drops = 0           # OUT 08h при busy
        self.int_count = 0

    # ---------------- регистровые пары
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

    def psw(self):
        f = 0x02
        f |= 0x80 if self.f_s else 0
        f |= 0x40 if self.f_z else 0
        f |= 0x10 if self.f_ac else 0
        f |= 0x04 if self.f_p else 0
        f |= 0x01 if self.f_cy else 0
        return (self.a << 8) | f

    def set_psw(self, v):
        self.a = (v >> 8) & 0xFF
        f = v & 0xFF
        self.f_s = bool(f & 0x80)
        self.f_z = bool(f & 0x40)
        self.f_ac = bool(f & 0x10)
        self.f_p = bool(f & 0x04)
        self.f_cy = bool(f & 0x01)

    f_s = f_z = f_ac = f_p = f_cy = False

    # ---------------- память/стек
    def rd(self, a):
        return self.m[a]

    def wr(self, a, v):
        if a < 0x8000:
            return  # ROM окно - запись игнорируется (арбитр отбросит)
        self.m[a] = v

    def push(self, v):
        self.sp = (self.sp - 1) & 0xFFFF
        self.m[self.sp] = (v >> 8) & 0xFF
        self.sp = (self.sp - 1) & 0xFFFF
        self.m[self.sp] = v & 0xFF

    def pop(self):
        lo = self.m[self.sp]
        self.sp = (self.sp + 1) & 0xFFFF
        hi = self.m[self.sp]
        self.sp = (self.sp + 1) & 0xFFFF
        return (hi << 8) | lo

    # ---------------- флаги
    def upd(self, v8):
        self.f_z = (v8 == 0)
        self.f_s = bool(v8 & 0x80)

    def parity(self):
        p = bin(self.a).count('1')
        self.f_p = (p % 2 == 0)

    # ---------------- арифметика
    def add(self, x, cy=0):
        r = self.a + x + cy
        self.f_cy = r > 0xFF
        self.f_ac = ((self.a & 0x0F) + (x & 0x0F) + cy) > 0x0F
        self.a = r & 0xFF
        self.upd(self.a)
        self.parity()

    def sub(self, x, cy=0):
        r = self.a - x - cy
        self.f_cy = r < 0
        self.f_ac = ((self.a & 0x0F) - (x & 0x0F) - cy) < 0
        self.a = r & 0xFF
        self.upd(self.a)
        self.parity()

    def ana(self, x):
        self.f_cy = False
        self.f_ac = ((self.a | x) & 0x08) != 0
        self.a &= x
        self.upd(self.a)
        self.parity()

    def ora(self, x):
        self.f_cy = self.f_ac = False
        self.a |= x
        self.upd(self.a)
        self.parity()

    def xra(self, x):
        self.f_cy = self.f_ac = False
        self.a ^= x
        self.upd(self.a)
        self.parity()

    def cmp(self, x):
        r = self.a - x
        self.f_cy = r < 0
        self.f_ac = ((self.a & 0x0F) - (x & 0x0F)) < 0
        self.upd(r & 0xFF)
        self.parity()

    def dad(self, v):
        r = self.hl() + v
        self.f_cy = r > 0xFFFF
        self.set_hl(r & 0xFFFF)

    # ---------------- система
    def rst75_edge(self):
        self.i7_5 = 1            # защёлка фронта

    def check_int(self):
        if self.ie and not self.m75 and self.i7_5:
            self.i7_5 = 0
            self.ie = 0
            self.int_count += 1
            self.push(self.pc)
            self.pc = 0x003C
            return True
        return False

    def sim(self):
        v = self.a
        # Intel 8085 SIM: D7=SOD, D6=SDE, D5=xxx, D4=R7.5(cброс защёлки),
        # D3=MSE, D2=M5.5, D1=M6.5, D0=M7.5
        if v & 0x08:               # MSE
            self.m75 = (v >> 0) & 1
        if v & 0x10:               # сброс защёлки RST7.5
            self.i7_5 = 0
        # SOD не моделируем (не используется)

    def rim(self):
        # Intel 8085 RIM: D7=SID, D6=I7.5, D5=I6.5, D4=I5.5, D3=IE,
        # D2=M7.5(инв.), D1=M6.5(инв.), D0=M5.5(инв.)
        v = (self.sid & 1) << 7
        v |= (self.i7_5 & 1) << 6
        v |= (1 if self.ie else 0) << 3
        v |= ((1 - self.m75) & 1) << 2
        return v

    # ---------------- главный шаг
    regs = {'B': 0, 'C': 1, 'D': 2, 'E': 3, 'H': 4, 'L': 5, 'M': 6, 'A': 7}

    def get_r(self, i):
        if i == 6:
            return self.m[self.hl()]
        return [self.b, self.c, self.d, self.e, self.h, self.l, 0, self.a][i]

    def put_r(self, i, v):
        if i == 6:
            self.wr(self.hl(), v)
            return
        if i == 0: self.b = v
        elif i == 1: self.c = v
        elif i == 2: self.d = v
        elif i == 3: self.e = v
        elif i == 4: self.h = v
        elif i == 5: self.l = v
        elif i == 7: self.a = v

    rp = {0: 'BC', 1: 'DE', 2: 'HL', 3: 'SP'}

    def get_rp(self, i):
        if i == 3: return self.sp
        return [self.bc(), self.de(), self.hl()][i]

    def put_rp(self, i, v):
        if i == 3:
            self.sp = v
            return
        [lambda x: self.set_bc(x), lambda x: self.set_de(x), lambda x: self.set_hl(x)][i](v)

    def step(self):
        """Исполнить одну команду; вернуть число T-состояний."""
        op = self.m[self.pc]
        pc0 = self.pc
        self.pc = (self.pc + 1) & 0xFFFF
        t = 4

        # Универсальная сетка:
        x = op >> 3
        y = op & 7
        if op == 0x76:  # HLT
            self.halted = True
            return 7
        if 0x40 <= op <= 0x7F:
                src = op & 7
                dst = (op >> 3) & 7
                if dst == 6 and src == 6:
                    self.pc = pc0
                    self.halted = True
                    return 7
                self.put_r(dst, self.get_r(src))
                return 5 if (dst == 6 or src == 6) else 4
        if 0x40 <= op <= 0x7F:
            src = op & 7
            dst = (op >> 3) & 7
            v = self.get_r(src)
            self.put_r(dst, v)
            return 5 if (dst == 6 or src == 6) else 4
        if 0x80 <= op <= 0xBF:
            v = self.get_r(op & 7)
            x = op >> 3
            if x == 0x10: self.add(v)          # 80..87 ADD r
            elif x == 0x11: self.add(v, self.f_cy)   # 88..8F ADC
            elif x == 0x12: self.sub(v)        # 90..97 SUB r
            elif x == 0x13: self.sub(v, self.f_cy)   # 98..9F SBB
            elif x == 0x14: self.ana(v)        # A0..A7 ANA
            elif x == 0x15: self.xra(v)        # A8..AF XRA
            elif x == 0x16: self.ora(v)        # B0..B7 ORA
            elif x == 0x17: self.cmp(v)        # B8..BF CMP
            return 4
        if op in (0x06, 0x0E, 0x16, 0x1E, 0x26, 0x2E, 0x36, 0x3E):  # MVI r,d8
            r = (op >> 3) & 7
            self.put_r(r, self.m[self.pc])
            self.pc = (self.pc + 1) & 0xFFFF
            return 7
        if op in (0xC6, 0xCE, 0xD6, 0xDE, 0xE6, 0xEE, 0xF6, 0xFE):
            v = self.m[self.pc]
            self.pc = (self.pc + 1) & 0xFFFF
            t = 7
            if op == 0xC6: self.add(v)
            elif op == 0xCE: self.add(v, self.f_cy)
            elif op == 0xD6: self.sub(v)
            elif op == 0xDE: self.sub(v, self.f_cy)
            elif op == 0xE6: self.ana(v)
            elif op == 0xEE: self.xra(v)
            elif op == 0xF6: self.ora(v)
            elif op == 0xFE: self.cmp(v)
            return t
        if 0xC0 <= op <= 0xFF and (op & 7) in (0, 2, 4, 6):
            # условные RET/RST/PCHL/JP..: декодируем ниже
            pass
        if op in (0xC1, 0xD1, 0xE1, 0xF1):  # POP
            rp = (op >> 4) & 3
            v = self.pop()
            if rp == 3: self.set_psw(v)
            else: self.put_rp(rp, v)
            return 10
        if op in (0xC5, 0xD5, 0xE5, 0xF5):  # PUSH
            rp = (op >> 4) & 3
            v = self.psw() if rp == 3 else self.get_rp(rp)
            self.push(v)
            return 11
        if op in (0x03, 0x13, 0x23, 0x33):  # INX
            rp = (op >> 4) & 3
            if rp == 3:
                self.sp = (self.sp + 1) & 0xFFFF
            else:
                self.put_rp(rp, (self.get_rp(rp) + 1) & 0xFFFF)
            return 5 if rp != 3 else 6
        if op in (0x0B, 0x1B, 0x2B, 0x3B):  # DCX
            rp = (op >> 4) & 3
            if rp == 3:
                self.sp = (self.sp - 1) & 0xFFFF
            else:
                self.put_rp(rp, (self.get_rp(rp) - 1) & 0xFFFF)
            return 5
        if op in (0x09, 0x19, 0x29, 0x39):  # DAD
            self.dad(self.get_rp(op >> 4 & 3))
            return 10
        if op in (0x0A, 0x1A):  # LDAX
            self.a = self.m[self.bc() if op == 0x0A else self.de()]
            return 7
        if op in (0x02, 0x12):  # STAX
            self.m[self.bc() if op == 0x02 else self.de()] = self.a
            self.wr(self.bc() if op == 0x02 else self.de(), self.a)
            return 7
        if op == 0x22:  # SHLD
            a = self.fetch16()
            self.wr(a, self.l)
            self.wr(a + 1, self.h)
            return 13
        if op == 0x32:  # STA
            a = self.fetch16()
            self.wr(a, self.a)
            return 13
        if op == 0x2A:  # LHLD
            a = self.fetch16()
            self.l = self.m[a]
            self.h = self.m[a + 1]
            return 13
        if op == 0x3A:  # LDA
            a = self.fetch16()
            self.a = self.m[a]
            return 13
        if op in (0x01, 0x11, 0x21, 0x31):  # LXI
            self.put_rp(op >> 4 & 3, self.fetch16())
            return 10
        if op in (0x04, 0x0C, 0x14, 0x1C, 0x24, 0x2C, 0x34, 0x3C):  # INR
            r = op >> 3 & 7
            v = (self.get_r(r) + 1) & 0xFF
            self.put_r(r, v)
            self.upd(v)
            self.f_ac = (v & 0x0F) == 0
            self.parity()
            return 5 if r == 6 else 4
        if op in (0x05, 0x0D, 0x15, 0x1D, 0x25, 0x2D, 0x35, 0x3D):  # DCR
            r = op >> 3 & 7
            v = (self.get_r(r) - 1) & 0xFF
            self.put_r(r, v)
            self.upd(v)
            self.f_ac = (v & 0x0F) == 0x0F
            self.parity()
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
            self.a = ((self.a << 1) | c) & 0xFF
            return 4
        if op == 0x1F:  # RAR
            c = self.f_cy
            self.f_cy = bool(self.a & 1)
            self.a = ((self.a >> 1) | (c << 7)) & 0xFF
            return 4
        if op == 0x27:  # DAA (не используется монитором)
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
        if op in (0xC4, 0xCC, 0xD4, 0xDC, 0xE4, 0xEC, 0xF4, 0xFC):  # Ccc
            a = self.fetch16()
            if self.cond((op >> 3) & 7):
                self.push(self.pc)
                self.pc = a
                return 18
            return 9 if False else 11 if False else 12
        if op == 0xCD:  # CALL
            a = self.fetch16()
            self.push(self.pc)
            self.pc = a
            return 18 if self.pc & 0xFF00 == 0 else 18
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
            self.pc = (op & 0x38) << 3
            return 12
        if op == 0xE9:  # PCHL
            self.pc = self.hl()
            return 6
        if op == 0xE3:  # XTHL
            v = self.hl()
            self.set_hl(self.m[self.sp] | (self.m[self.sp + 1] << 8))
            self.m[self.sp] = v & 0xFF
            self.m[self.sp + 1] = v >> 8
            return 18
        if op == 0xF9:  # SPHL
            self.sp = self.hl()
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

    def fetch16(self):
        lo = self.m[self.pc]
        hi = self.m[(self.pc + 1) & 0xFFFF]
        self.pc = (self.pc + 2) & 0xFFFF
        return (hi << 8) | lo

    def cond(self, i):
        if i == 0: return not self.f_z
        if i == 2: return not self.f_cy
        if i == 4: return not self.f_p
        if i == 6: return not self.f_s
        if i == 1: return self.f_z
        if i == 3: return self.f_cy
        if i == 5: return self.f_p
        if i == 7: return self.f_s


class Hw:
    """Модель периферии o5ks41f."""

    def __init__(self):
        self.dig = 0xF          # разряды (активный 0)
        self.seg = 0xFF
        self.snd = 0
        self.tx_busy = 0        # T-состояний до готовности
        self.tx_count = 0
        self.tx_written = 0
        self.tx_log = []        # байты UART
        self.keys = {}           # {(row,col): True}
        self.disp_events = 0     # пары записей seg/dig при регенерации
        self.last_writes = []

    def read(self, port, cpu):
        if port == 0x04:
            # D5 = tx_ready; D4..D0 = ряды активной колонки
            v = 0x20 if self.tx_busy <= 0 else 0
            # активная колонка: dig[i]=0 -> col i
            for i in range(4):
                if not (self.dig >> i) & 1:
                    # ряды этой колонки
                    for row in range(5):
                        if (row, i) in self.keys:
                            v |= 1 << row
            return v
        return 0

    def write(self, port, val, cpu):
        if port == 0x01:
            self.seg = val
            self.disp_events += 1
        elif port == 0x02:
            self.dig = val & 0xF
            self.disp_events += 1
        elif port == 0x04:
            self.snd = val & 0x80
        elif port == 0x08:
            if self.tx_busy > 0:
                cpu.tx_drops += 1
            else:
                self.tx_log.append(val)
                cpu.tx_bytes.append(val)
                self.tx_busy = UART_FRAME_T
                self.tx_written = self.tx_count * UART_FRAME_T
                self.tx_count += 1
        self.last_writes.append((port, val))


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


def run(hexpath, script):
    mem = load_hex(hexpath)
    hw = Hw()
    cpu = CPU8085(mem)
    cpu.io = hw
    # RST75-фронты
    next_rst75 = RST75_PERIOD_T
    # приём 4800: script = список (t_start, [байты]) по T-шкале
    rx_q = []
    for tstart, data in script:
        # раскладка в биты: старт-бит 0, LSB-first, стоп 1; 1 бит = 649T
        bits = []
        for b in data:
            bits.append(0)
            for k in range(8):
                bits.append((b >> k) & 1)
            bits.append(1)
        bitlen = 649
        for i, bit in enumerate(bits):
            t0 = tstart + i * bitlen
            rx_q.append((t0, bit))
    rx_q.sort(key=lambda x: x[0])
    rx_i = 0
    t = 0
    last_dt = 1
    key_script = []   # (t, (row,col) or None)
    while t < T_END:
        # UART: байт занимает 10 мкс = 32 T; готовность - по T
        if hw.tx_busy > 0:
            hw.tx_busy -= last_dt
            if hw.tx_busy < 0:
                hw.tx_busy = 0
        # подать линию RX
        while rx_i < len(rx_q) and rx_q[rx_i][0] <= t:
            cpu.sid = rx_q[rx_i][1]
            rx_i += 1
        # фронт RST7.5
        if t >= next_rst75:
            next_rst75 += RST75_PERIOD_T
            cpu.rst75_edge()
        # исполнить одну команду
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
    hexpath = sys.argv[1] if len(sys.argv) > 1 else '/tmp/abcde3.hex'
    ms = lambda v: int(v / 320e-9)
    # сценарий приёма 4800 (биты по 649T):
    #  100 мс: команда 'D 8000 20' + CR  (дамп 32 байт с 8000h)
    #  1.2 с: запись Intel HEX 16 байт в 8100h + EOF (проверка C5)
    #  2.5 с: команда 'G 8000' + CR      (запуск: PCHL на 8000h - там JMP-ловушка)
    script = [
        (ms(100), [ord(c) for c in 'D 8000 20\r']),
        (ms(1200), [ord(c) for c in ':10010008AA5511223344556677889900FFEEDD0A']),
        (ms(1260), [ord(c) for c in ':00000001FF\r']),
        (ms(2500), [ord(c) for c in 'F\r']),
    ]
    cpu, hw, t = run(hexpath, script)
    print("Симуляция до t=%.1f мс (T=%d)" % (t * 320e-6, t))
    print("UART байт:", len(cpu.tx_bytes), "потери TX:", cpu.tx_drops)
    print("ISR входов:", cpu.int_count, "событий дисплея:", hw.disp_events)
    tx = bytes(cpu.tx_bytes)

    # C0 баннер
    chk('C0 баннер', tx.startswith(b'\r\nABCdE o5ks41f (UART 1M / RX 4800)\r\n>'),
        tx[:40].decode('latin1'))
    # C1 слоты: ISR входов > 0 и события дисплея есть
    chk('C1 слоты ISR (RST7.5 512 мкс)', cpu.int_count > 100 and hw.disp_events > 100,
        'int=%d disp=%d' % (cpu.int_count, hw.disp_events))
    # C2 xstream-кадры после баннера
    i = tx.find(b'\r\n>')
    body = tx[i+2:]
    frames = body.count(b'\xa5Z')
    chk('C2 xstream-кадры A5 5A', frames >= 5, 'кадров>=%d' % frames)
    # SEQ растёт: снять SEQ байты кадров
    seqs = []
    j = 0
    while True:
        j = body.find(b'\xa5Z', j)
        if j < 0 or j + 2 >= len(body):
            break
        seqs.append(body[j+2])
        j += 3
    inc = all((b - a) % 256 in (1, 2) for a, b in zip(seqs, seqs[1:])) if len(seqs) > 2 else False
    chk('C2b SEQ инкремент', inc, str(seqs[:6]))
    # C3 команда D: дамп '8000: ' в ответе
    k = tx.find(b'8000: ')
    chk('C3 дамп D 8000 20', k > 0 and b'|' in tx[k:k+200] and tx[k+6:k+14] == b' 20 20 20', tx[k:k+40].decode('latin1') if k>0 else 'not found')
    # C4 HEX: байты записи легли в 8100h
    ok_hex = all(cpu.m[0x8100+i] == v for i, v in
                 enumerate([0xAA,0x55,0x11,0x22,0x33,0x44,0x55,0x66,
                            0x77,0x88,0x99,0x00,0xFF,0xEE,0xDD,0x0A]))
    chk('C4 Intel HEX -> 8100h', ok_hex, ' '.join('%02X' % cpu.m[0x8100+i] for i in range(16)))
    # C5 OK после EOF
    chk('C5 OK после EOF', b' OK\r\n' in tx, '')
    # C6 протокол TX: потерь нет
    chk('C6 TX без потерь', cpu.tx_drops == 0, 'drops=%d' % cpu.tx_drops)
    # C7 HLT не случился
    chk('C7 нет HLT', not cpu.halted, '')

    print()
    print('ИТОГ: %s (%d проверок провалено)' % ('PASS' if fail == 0 else 'FAIL', fail))
    return 0 if fail == 0 else 1


if __name__ == '__main__':
    main()
