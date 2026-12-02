#!/bin/bash
# run_v4.sh — компиляция и запуск симуляций v4 stage1 (дисплей + клавиатура).
# Матрица: 3 программы x 3 варианта дизайна (orig, fixB, fixD) = 8 прогонов.
# Прогон orig/frame и orig/kb показывают поведение ИСХОДНОГО дизайна,
# fixB/fixD — исправленного (см. ANALYSIS_V4_STAGE1.md).
set -u
cd /home/z/my-project
IV=tools/iverilog/root/usr/bin/iverilog
VVP=tools/iverilog/root/usr/bin/vvp
G=CPLD-plus-8085/Gamma
S=scripts/cpld8085
LOG=$G/v4gen/sim/logs
mkdir -p "$LOG" work

FL="-DCPU_ALE_W=160 -DCPU_WR_W=480 -DCPU_RD_W=480 -DCPU_WD_DLY=40 -DCPU_WD_HOLD=100 -DCPU_WR_TAIL=160 -DCPU_RD_TAIL=160 -DCPU_HABF=210 -DCPU_HONOR_HOLD -DCPU_HOLD_V3 -I $G/v4gen -I $G -I $S"
TB="$G/v4gen/tb_v4_stage1.v $S/sim_prims.v"

# имя_прогона  программа  STOP  вариант_дизайна  MODE
# Прогоны *_r500 — СТРЕСС: /WR поднимается на 20 нс ПОЗЖЕ фронта CLK OUT
# в T3 (CPU_WR_W=500 вместо 480). По ДШ фаза подъёма /WR к фронту CLK OUT
# в T3 не гарантирована; это вскрывает гонку второго строба.
JOBS="
strobe_orig    prog_v4_strobe 400000  test_cpld_8085_v4_stage1.v        V4_MODE_STROBE
strobe_fixB    prog_v4_strobe 400000  test_cpld_8085_v4_stage1_fixB.v   V4_MODE_STROBE
strobe_fixD    prog_v4_strobe 400000  test_cpld_8085_v4_stage1_fixD.v   V4_MODE_STROBE
frame_orig     prog_v4_naive  1500000 test_cpld_8085_v4_stage1.v        V4_MODE_FRAME
frame_fixB     prog_v4_naive  1500000 test_cpld_8085_v4_stage1_fixB.v   V4_MODE_FRAME
kb_orig        prog_v4_clean  3000000 test_cpld_8085_v4_stage1.v        V4_MODE_KB
kb_fixB        prog_v4_clean  3000000 test_cpld_8085_v4_stage1_fixB.v   V4_MODE_KB
kb_fixD        prog_v4_clean  3000000 test_cpld_8085_v4_stage1_fixD.v   V4_MODE_KB
strobe_orig_r500 prog_v4_strobe 400000 test_cpld_8085_v4_stage1.v        V4_MODE_STROBE
strobe_fixB_r500 prog_v4_strobe 400000 test_cpld_8085_v4_stage1_fixB.v   V4_MODE_STROBE
strobe_fixD_r500 prog_v4_strobe 400000 test_cpld_8085_v4_stage1_fixD.v   V4_MODE_STROBE
"

echo "$JOBS" | while read -r name prog stop design mode; do
    [ -z "$name" ] && continue
    WRW=480
    case "$name" in *_r500) WRW=500;; esac
    echo "COMPILE $name ($design, $prog, CPU_WR_W=$WRW)"
    timeout 300 $IV -g2005 -o "/tmp/v4_$name.vvp" $FL -DCPU_WR_W=$WRW -D$mode -DSTOP=$stop \
        '-DMEMFILE="CPLD-plus-8085/Gamma/v4gen/sim/'$prog'.memh"' \
        $TB "$G/v4gen/$design" || { echo "COMPILE FAIL $name"; exit 1; }
done || { echo "СБОЙ КОМПИЛЯЦИИ"; exit 1; }

echo "=== RUN ==="
echo "$JOBS" | while read -r name prog stop design mode; do
    [ -z "$name" ] && continue
    ( $VVP "/tmp/v4_$name.vvp" > "$LOG/$name.log" 2>&1 && echo "RUN OK $name" || echo "RUN FAIL $name" ) &
    while [ $(jobs -r | wc -l) -ge 4 ]; do wait -n; done
done
wait
echo "ALL_DONE, логи в $LOG"
