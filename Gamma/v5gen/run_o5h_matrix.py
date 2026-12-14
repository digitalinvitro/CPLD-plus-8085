#!/usr/bin/env python3
# run_o5h_matrix.py — o5g (база) vs o5h / o5i / o5j (уровневые варианты) на BFM
# tb_i8085_dma_write_v2: фазовый свип PHASE=0..35 (шаг 5), разбор VCD по каждому
# циклу записи, проверка данных ОЗУ (55/AA/01/00), конфликт драйверов AD,
# период циклов. Формат вывода = run_o5g_matrix.py (сравнимость таблиц).
import os, subprocess, sys, re, shutil, statistics, json

sys.path.insert(0, '/home/z/my-project/scripts/cpld8085/rtl_sim')
from plot_wr_cycle import load

ROOT = '/home/z/my-project'
IV = f'{ROOT}/tools/iverilog/root/usr/bin/iverilog'
VVP = f'{ROOT}/tools/iverilog/root/usr/bin/vvp'
S = f'{ROOT}/scripts/cpld8085/rtl_sim/src_utf8'
W = f'{ROOT}/scripts/cpld8085/rtl_sim/work/dma5h'
os.makedirs(W, exist_ok=True)

VARIANTS = {
    'o5g': [f'{S}/tb_i8085_dma_write_v2.v', f'{S}/cpld_plus_8085_o5g.v'],
    'o5h': [f'{S}/tb_i8085_dma_write_v2.v', f'{S}/cpld_plus_8085_o5h.v'],
    'o5i': [f'{S}/tb_i8085_dma_write_v2.v', f'{S}/cpld_plus_8085_o5i.v'],
    'o5j': [f'{S}/tb_i8085_dma_write_v2.v', f'{S}/cpld_plus_8085_o5j.v'],
}

def run(tag, phase, force=False):
    d = f'{W}/{tag}'
    os.makedirs(d, exist_ok=True)
    vvp = f'{d}/tb.vvp'
    if force or not os.path.exists(vvp):
        r = subprocess.run([IV, '-g2005', '-o', vvp, '-I', S] + VARIANTS[tag],
                           capture_output=True, text=True)
        if r.returncode:
            print(f'[{tag}] COMPILE FAIL'); print(r.stderr[:800]); return None, None
    r = subprocess.run([VVP, vvp, f'+PHASE={phase}'], capture_output=True, text=True,
                       cwd=d, timeout=300)
    log = r.stdout + r.stderr
    open(f'{d}/run_p{phase}.log', 'w').write(log)
    vcd = f'{d}/tb_i8085_dma_write_v2.vcd'
    if os.path.exists(vcd):
        shutil.copy(vcd, f'{d}/p{phase}.vcd')
    return log, f'{d}/p{phase}.vcd' if os.path.exists(f'{d}/p{phase}.vcd') else None

def cycles_from_vcd(path):
    sig = load(path)
    P = 'tb_i8085_dma_write_v2.'
    def ch(n):
        return sig.get(P + n) or sig.get(P + 'u_dut.' + n) or []
    def val(n, t):
        c = ch(n); v = None
        for tt, vv in c:
            if tt <= t: v = vv
            else: break
        return v
    def edge(n, t0, t1, want=None):
        c = ch(n); prev = None
        for tt, vv in c:
            if t0 < tt <= t1:
                if want is None or vv == want:
                    return tt, vv, prev
            prev = vv
        return None
    out = []
    wr = ch('WRn')
    if not wr: return out
    starts = []
    prev = None
    for t, v in wr:
        if v == '0' and prev != '0': starts.append(t)
        prev = v
    for i, t0 in enumerate(starts):
        c = {'wr_fall': t0}
        e = edge('WRn', t0, t0 + 2000000, '1'); c['wr_rise'] = e[0] if e else None
        e = edge('HLDA', t0 - 2600000, t0 + 2600000, '1'); c['hlda_up'] = e[0] if e else None
        if c['hlda_up']:
            e2 = edge('HLDA', c['hlda_up'], c['hlda_up'] + 2000000, '0')
            c['hlda_dn'] = e2[0] if e2 else None
            e3 = edge('cpu_ad_oe', c['hlda_up'], c['hlda_up'] + 2000000, '0')
            c['cpu_rel'] = e3[0] if e3 else None
        for cand in ['u_dut.cpu_ad_oe', 'cpu_ad_oe']:
            cc = sig.get(P + cand)
            if not cc: continue
            prev = None; hit = None
            for tt, vv in cc:
                if t0 - 500000 < tt <= t0 + 3000000 and vv == '1' and prev != '1':
                    hit = tt; break
                prev = vv
            if hit: c['arb_on'] = hit; break
        e5 = edge('WE_n', t0, t0 + 2500000, '0'); c['we_fall'] = e5[0] if e5 else None
        if c['we_fall']:
            e6 = edge('WE_n', c['we_fall'], t0 + 2500000, '1'); c['we_rise'] = e6[0] if e6 else None
        if c.get('arb_on') and c.get('cpu_rel'):
            a, r = c['arb_on'], c['cpu_rel']
            c['overlap'] = max(0, r - a) if a < r else 0
        if c.get('we_rise'):
            t_mid = (c['we_fall'] + c['we_rise']) // 2
            v = val('u_dut.cpld_d_r', t_mid) or val('cpld_d_r', t_mid)
            c['data'] = v
        out.append(c)
    return out

def data_ok(log):
    return re.findall(r'SRAM WRITE.*ADDR\s*=\s*(\w+)\s*<=\s*DATA\s*=\s*(\w+)', log)

print('=' * 118)
print('СРАВНЕНИЕ o5g (база) / o5h / o5i / o5j на tb_i8085_dma_write_v2 (BFM ДШ-тайминги)')
print('=' * 118)
table = {}
for name in VARIANTS:
    per_phase = []
    for ph in range(0, 40, 5):
        log, vcd = run(name, ph)
        if log is None: continue
        cyc = cycles_from_vcd(vcd) if vcd else []
        per_phase.append((ph, log, cyc))
    table[name] = per_phase

summary = {}
for name, pp in table.items():
    rows = []
    for ph, log, cyc in pp:
        if not cyc: continue
        c0 = cyc[0]
        row = {
            'phase': ph,
            'hlda_up': c0.get('hlda_up'),
            'we_fall': c0.get('we_fall'),
            'we_rise': c0.get('we_rise'),
            'arb_on': c0.get('arb_on'),
            'cpu_rel': c0.get('cpu_rel'),
            'overlap': c0.get('overlap', 0) or 0,
            'period': (cyc[1]['wr_fall'] - cyc[0]['wr_fall']) if len(cyc) > 1 else None,
            'n_cycles': len(cyc),
            'ram': data_ok(log),
            'contention': log.count('BUS CONTENTION'),
            'ok': 'УСПЕХ' in log,
        }
        if row['hlda_up'] and row['we_fall']:
            row['we_fall_rel'] = row['we_fall'] - row['hlda_up']
            row['arb_on_rel'] = (row['arb_on'] - row['hlda_up']) if row['arb_on'] else None
            row['cpu_rel_rel'] = (row['cpu_rel'] - row['hlda_up']) if row['cpu_rel'] else None
        rows.append(row)
    summary[name] = rows

for name, rows in summary.items():
    print(f'\n### {name}: прогонов {len(rows)}, УСПЕХ {sum(r["ok"] for r in rows)}/{len(rows)}')
    if not rows: continue
    def med(k):
        vals = [r[k] for r in rows if r.get(k) is not None]
        return statistics.median(vals) if vals else None
    hdr = ['PHASE', 'HLDA↑', 'WE#↓(+HLDA)', 'arb_oe↑(+HLDA)', 'ЦП_отп(+HLDA)', 'overlap нс', 'период нс', 'cycles', 'CONTENTION']
    vals = [med('phase'), med('hlda_up'), med('we_fall_rel'), med('arb_on_rel'), med('cpu_rel_rel'), med('overlap'), med('period'), med('n_cycles'), med('contention')]
    print(' | '.join(hdr))
    print(' | '.join(('%s' % (round(v) if isinstance(v, float) else v)) for v in vals))
    r0 = rows[0]
    print('  RAM:', r0['ram'][:8], ' contention:', r0['contention'])

json.dump({n: [{k: v for k, v in r.items()} for r in rs] for n, rs in summary.items()},
          open(f'{W}/summary.json', 'w'), default=str)
print('\nSaved:', f'{W}/summary.json')
