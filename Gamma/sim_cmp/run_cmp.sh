#!/bin/bash
# Сравнительный пакет: 3 дизайна x 3 программы, параллельно по 4 задачи
cd /home/z/my-project
IV=tools/iverilog/root/usr/bin/iverilog
VVP=tools/iverilog/root/usr/bin/vvp
G=CPLD-plus-8085/Gamma
FL="-DTWP_REQ=10 -DSTOP=100000 -DCPU_ALE_W=160 -DCPU_WR_W=480 -DCPU_RD_W=480 -DCPU_WD_DLY=40 -DCPU_WD_HOLD=100 -DCPU_WR_TAIL=160 -DCPU_RD_TAIL=160 -DCPU_HABF=210 -DCPU_HONOR_HOLD -DCPU_HOLD_V3 -DRESET_ACTIVE_LOW -I CPLD-plus-8085/Gamma -I scripts/cpld8085"

# --- компиляции (последовательно, каждая ~1 мин) ---
for mem in test_RAM cmp_DISP5 cmp_monitor; do
  case $mem in
    test_RAM)  DMIN=4;;  cmp_DISP5) DMIN=4;;  cmp_monitor) DMIN=4;;
  esac
  timeout 120 $IV -g2005 -o /tmp/c_${mem}_R.vvp  $FL -DDMA_MIN=$DMIN '-DMEMFILE="scripts/memh/'$mem'.memh"' scripts/cpld8085/tb_cpld8085.v scripts/cpld8085/sim_prims.v $G/test_cpld_8085_R.v
  timeout 120 $IV -g2005 -o /tmp/c_${mem}_O1.vvp $FL -DDMA_MIN=$DMIN '-DMEMFILE="scripts/memh/'$mem'.memh"' scripts/cpld8085/tb_cpld8085.v scripts/cpld8085/sim_prims.v scripts/cpld8085/test_cpld_8085_R_o1_utf8.v
  timeout 120 $IV -g2005 -o /tmp/c_${mem}_O2.vvp $FL -DDMA_MIN=$DMIN '-DMEMFILE="scripts/memh/'$mem'.memh"' scripts/cpld8085/tb_cpld8085.v scripts/cpld8085/sim_prims.v scripts/cpld8085/test_cpld_8085_R_o2_utf8.v
  echo "COMPILED $mem"
done

# --- симуляции параллельно (по 4) ---
run() { $VVP /tmp/c_$1_$2.vvp > work/inv/cmp/$3_$2.log 2>&1; echo "RUN $1/$2 exit=$?"; }
export -f run 2>/dev/null
JOBS=""
for mem in test_RAM cmp_DISP5 cmp_monitor; do
  short=${mem#cmp_}; short=${short#test_}
  for t in R O1 O2 O3; do
    [ -f /tmp/c_${mem}_$t.vvp ] || continue
    echo "$mem $t ${short}" >> /tmp/cmp_jobs.txt
  done
done
cat /tmp/cmp_jobs.txt | xargs -P 4 -n 3 bash -c '$0 && tools/iverilog/root/usr/bin/vvp /tmp/c_$0_$1.vvp > work/inv/cmp/$2_$1.log 2>&1 && echo "RUN $0/$1 OK" || echo "RUN $0/$1 FAIL"' 
echo ALL_SIMS_DONE
