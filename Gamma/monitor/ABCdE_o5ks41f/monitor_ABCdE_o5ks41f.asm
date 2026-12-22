; =====================================================================
; monitor_ABCdE_o5ks41f -- монитор для платы retro_pcld с CPLD-дизайном
; o5ks41f (Gamma/v5gen/o5ks41f, XC95108). Пара жёстко связана:
; RTL o5ks41f <-> эта прошивка.
;
; ПРОТИВ fw_monitor_ACdE_tm_xstream v2.0.1 (пара RTL v37F-11) изменилось
; ЖЕЛЕЗО o5ks41f:
;
;   1. ТАЙМЕР RST 7.5: узел timer_div256 = 1 МГц-тик UART / 256 =
;      фронт каждые 512 мкс (hi_cnt[4] переполняется через 8 тактов
;      по 64 мкс). У v37F тик был 4 мкс. СЛЕДСТВИЕ: дисциплина TMIARM
;      (пульки снятия маски) НЕ НУЖНА - минимальный ISR ~60T = 19 мкс
;      << 512 мкс, ISR успевает отработать каждый фронт и выходит
;      просто с EI. OUT 06h ТАЙМЕР НЕ ПИШЕТ (порт зеркалит 02h = разряды
;      дисплея, унарный декод A1: 06h = DIG-запись, безобидна, но
;      НЕ ИСПОЛЬЗУЕМ). Тик НЕ ОСТАНАВЛИВАЕТСЯ - только маски SIM.
;
;   2. ПОРТЫ o5ks41f (унарный декод: seg=A0, dig=A1, kb=A2, tx=A3;
;      зеркала по модулю 16):
;        OUT 01h : сегменты A[7:0] (активный 0)
;        OUT 02h : разряды A[3:0] (активный 0; разряд = колонка скана)
;        OUT 04h : D7 = SND (зуммер)
;        OUT 08h : TXDATA -> UART 1 Мбод 8N1 (запись при busy -
;                  байт тихо теряется, ждать IN 04h D5=1)
;        IN  04h : D5 = tx_ready (1 = передатчик свободен),
;                  D4..D0 = ряды row4..row0 (1 = нажата; колонка =
;                  горящий разряд dig, R21-R25 тянут к GND)
;        SID = RX (приём 4800 бит-бенгом RIM, как v2.0.1)
;        RST 7.5 (003Ch) = фронт таймера 512 мкс
;
;   3. СЛОТ-СИСТЕМА: каждый 2-й вход в ISR = СЛОТ: скан 1 колонки +
;      регенерация 1 разряда (каденция слота = 1,024 мс, полный обход
;      дисплея/клавиатуры ~4,1 мс; слот ~530T=170 мкс -> занятость ЦП
;      слотами ~17%, xstream-кадр в главном цикле не страдает).
;      Дисплей: как в o4b - гашение -> разряд -> глиф, тетрада глифа
;      = '1' горит (таблица GTBL), при OUT берётся CMA (инверсия).
;      Звук: бит D7 порта 04h (SND) - прямой бит, не тактированный
;      фазой (звук простым квадратом из главного цикла).
;
;   4. XSTREAM (экран B000h..B7CFh, 2000 Б): кадр A5 5A [SEQ] + 2000 Б
;      в UART 1 Мбод. Пейсинг - ПОЛЛИНГ tx_ready (IN 04h D5): после
;      каждого байта ждём готовности (на 3,125 МГц один байт 10 мкс =
;      31,25T; цикл поллинга IN+ANI+JZ ~35T - почти без задержек).
;      ISR-вставки удлиняют межбайтовые гэпы (ноль отбросов TX).
;      Клиент xstream_view.ps1 (COM @1000000 8N1) - без изменений.
;
;   5. ДИСЦИПЛИНА B/F/GO: TMOFF = DI + SIM 1Fh (маски 7.5/6.5/5.5 +
;      сброс защёлки RST 7.5 - раскладка SIM Intel: D0=M7.5, D1=M6.5,
;      D2=M5.5, D3=MSE, D4=R7.5-сброс, D6=SDE, D7=SOD; выводы v2.0.1).
;      TMON = DI + SIM 1Fh + чистка KRAW/DPIDX + SIM 0Eh (7.5 разрешён,
;      6.5/5.5 замаскированы) + EI. GO: TMOFF - программе 100% ЦП;
;      нужен тик - EI + SIM 0Eh (вектор 003Ch = TMISR монитора).
;      RAM-тест: 8000h..FEE7h (стек FFD2h..FFE7h + KRAW/переменные
;      FFE8h..FFFFh исключены; ISR под TMOFF не толкает стек).
;
;   6. ПРИЁМ КОМАНД ТЕРМИНАЛА 4800 8N1: RIM/SID в главном цикле (KRDY:
;      линия ждёт старт-бит, на фронт попадаем с точностью пол-такта
;      1,6 мкс - при 512 мкс тике это 0,3% джиттера). Команды как
;      ACdE v4.04: D [addr [len]] дамп / E addr bb.. запись / G [addr]
;      запуск / F RAM-тест / :Intel HEX автозагрузка / H справка.
;      Эхо каждого принятого байта - через UART 1М (терминал ПК на
;      1М читает всё; отдельно приём 4800 - необязательный канал).
;
; СБОРКА (asm85.py, кодировка UTF-8):
;   python3 ../../tools/asm85.py monitor_ABCdE_o5ks41f.asm -o \
;           monitor_ABCdE_o5ks41f.hex -l monitor_ABCdE_o5ks41f.lst
; Прошивка: flash A29040B, offset 0000h (ROM-окно 0000h-7FFFh).
;
; КЛАВИАТУРА (матрица 5x4, как v2.0.1): тетрады 0-F + Enter + F1
; (меню) + F2 (показ адреса); меню: A=адрес C=код D=просмотр E=выполнить
; B=загрузчик Intel HEX (приём 4800) F=RAM-тест. Выход из зависшего
; режима - RESET.
;
; ОЗУ: экран B000h..B7CFh, переменные FFE8h..FFFFh, стек с FFE7h вниз
; (SP0 = FFE8h). Глубина стека: XSEND (4 push) + слот ISR (PSW+B/D/H +
; RST-адрес) ~ 24 Б.
; =====================================================================

; ---- порты o5ks41f ----
SEGP    EQU 01h             ; сегменты (активный 0; 1 = горит в глифе)
DIGP    EQU 02h             ; разряды A[3:0] (активный 0) = колонки скана
KBP     EQU 04h             ; OUT: D7=SND; IN: D5=tx_ready, D4..D0=ряды
TXP     EQU 08h             ; TXDATA -> UART 1 Мбод 8N1 (унарно A3)

; ---- константы тайминга (CPU 3,125 МГц, T = 320 нс; бит 4800 = 208 мкс) ----
RXHB    EQU 19              ; полбита 4800 (PAUSE-итераций, ~103 мкс)
RXHBT   EQU 10              ; полбита минус путь детекта (XSGOT/TXBGOT
                            ; ~50 мкс): синхронизация TERM_POLL-приёма
RXFB    EQU 41              ; бит приёма 4800 (~208 мкс; 75T фикс + 41x14T)
K_MS    EQU 130             ; DLMS-единица ~1,0 мс (130 x 24T x 320 нс)
TQ_MS   EQU 15              ; дебаунс отпускания ~15 мс (DLMS-единиц)

; ---- маски SIM (раскладка Intel 8085, выводы v2.0.1) ----
SIM_FULL EQU 1Fh            ; MSE+M7.5+M6.5+M5.5 + сброс защёлки RST 7.5
SIM_RUN  EQU 0Eh            ; MSE+M6.5+M5.5: 7.5 РАЗРЕШЁН

; ---- коды клавиш ----
K_ENT   EQU 10h             ; Enter  (row3/col3)
K_F1    EQU 11h             ; F1     (row4/col1) - меню
K_F2    EQU 12h             ; F2     (row4/col2) - показ адреса
K_NONE  EQU 0FFh            ; пустая позиция матрицы

; ---- состояния ----
ST_MENU EQU 00h             ; меню "ABCdE"
ST_ADDR EQU 01h             ; ввод адреса
ST_PROG EQU 02h             ; ввод кода
ST_VIEW EQU 03h             ; просмотр кода
ST_SHOW EQU 04h             ; показ адреса (F2)

; ---- ОЗУ монитора (FFE8h..FFFFh) ----
SP0     EQU 0FFE8h          ; SP монитора (стек растёт вниз от FFE8h)
SNDST   EQU 0FFE8h          ; бит0 = тон вкл (прямой бит D7 порта 04h)
STATE   EQU 0FFE9h          ; 0=меню..4=показ
ADDRH   EQU 0FFEAh          ; текущий адрес (старший); в загрузчике = адрес записи
ADDRL   EQU 0FFEBh          ; текущий адрес (младший)
ADCNT   EQU 0FFECh          ; тетрады адреса (0..4); в загрузчике = счётчик байт данных
AF3     EQU 0FFEDh          ; тетрады адреса
AF2     EQU 0FFEEh
AF1     EQU 0FFEFh
AF0     EQU 0FFF0h
BDCNT   EQU 0FFF1h          ; введено тетрад байта (0..2)
BF1     EQU 0FFF2h
BF0     EQU 0FFF3h
DPIDX   EQU 0FFF4h          ; фаза регенерации 0..3 = колонка скана (владеет ISR)
DIGIMG  EQU 0FFF5h          ; глифы разрядов (прямые: 1 = горит)
DIGIMG0 EQU 0FFF5h
DIGIMG1 EQU 0FFF6h
DIGIMG2 EQU 0FFF7h
DIGIMG3 EQU 0FFF8h
PREVST  EQU 0FFF9h          ; прежний режим для F2
; --- парсер Intel HEX (кнопка B); FFFB-FFFF = шара с KRAW (как v2.0.1) ---
LST     EQU 0FFFAh          ; состояние: 0=ждём ':' 1=count 2=addr 3=type 4=data 5=chk
LNIB    EQU 0FFFBh          ; осталось тетрад в текущем байте поля (1..2)
LBPC    EQU 0FFFBh+1        ; осталось байт в текущем поле   = KRAW0
LACC    EQU 0FFFBh+2        ; накопитель тетрад текущего байта = KRAW1
LSUM    EQU 0FFFBh+3        ; сумма байт записи (mod 256)      = KRAW2
LTY     EQU 0FFFBh+4        ; тип последней записи             = KRAW3
; --- сырой образ клавиатуры (пишет ISR, читает главный цикл) ---
KRAW0   EQU 0FFFBh+1        ; ряды колонки 0 = LBPC
KRAW1   EQU 0FFFBh+2        ; ряды колонки 1 = LACC
KRAW2   EQU 0FFFBh+3        ; ряды колонки 2 = LSUM
KRAW3   EQU 0FFFBh+4        ; ряды колонки 3 = LTY
; --- дамп терминала D ---
DMPLENH EQU 0FFE2h          ; длина дампа (старший)
DMPLENL EQU 0FFE3h          ; длина дампа (младший)
DMPROW  EQU 0FFE4h          ; байт в строке дампа (1..16)
DMPSTH  EQU 0FFE5h          ; адрес начала строки дампа (H)
DMPSTL  EQU 0FFE6h          ; адрес начала строки дампа (L)
DMPCNT  EQU 0FFE7h          ; счётчик итераций строки
; --- xstream: экран -> UART 1М (B000h) ---
TXPORT  EQU TXP             ; TXDATA (08h)
XBUF    EQU 0B000h          ; ЭКРАН 80x25 = 2000 Б (B000h..B7CFh)
XSSEQ   EQU 0FFFAh          ; SEQ кадра mod 256 (шара с LST, чистка LOADM)
XSCNT   EQU XBUF+06E4h      ; живой счётчик SEQ в демо-экране (строка 22)

; =====================================================================
        ORG 0000h
        JMP START

; ---- векторная зона: глушилки EI;RET (снимают блокировку RST-приёма) ----
; TRAP = PGND на плате; 5.5/6.5 железно = 0 и замаскированы SIM.
        ORG 0008h           ; RST 1
        EI
        RET
        ORG 0010h           ; RST 2
        EI
        RET
        ORG 0018h           ; RST 3
        EI
        RET
        ORG 0020h           ; RST 4
        EI
        RET
        ORG 0024h           ; TRAP - защитная заглушка
        EI
        RET
        ORG 0028h           ; RST 5
        EI
        RET
        ORG 002Ch           ; RST 5.5
        EI
        RET
        ORG 0030h           ; RST 6
        EI
        RET
        ORG 0034h           ; RST 6.5
        EI
        RET
        ORG 0038h           ; RST 7
        EI
        RET
        ORG 003Ch           ; RST 7.5 = фронт таймера 512 мкс
        JMP TMISR

; =====================================================================
; Таблицы (ORG 0044h)
; =====================================================================
        ORG 0044h
; ---- глифы '0'..'F' (a,b,c,d,e,f,g = D0..D6; 1 = горит) ----
GTBL:   DB 3Fh              ; '0'
        DB 06h              ; '1'
        DB 5Bh              ; '2'
        DB 4Fh              ; '3'
        DB 66h              ; '4'
        DB 6Dh              ; '5'
        DB 7Dh              ; '6'
        DB 07h              ; '7'
        DB 7Fh              ; '8'
        DB 6Fh              ; '9'
        DB 77h              ; 'A'
        DB 7Ch              ; 'b'
        DB 39h              ; 'C'
        DB 5Eh              ; 'd'
        DB 79h              ; 'E'
        DB 71h              ; 'F'

; ---- биты разрядов/колонок (индекс 0..3: DIG0 правый..DIG3 левый) ----
; активный разряд dig[i]=0 -> колонка col[i]='1' (совмещение o4b)
BITTBL: DB 01h,02h,04h,08h

; ---- КАРТА КЛАВИШ: KEYTBL[row*4+col] ----
KEYTBL: DB 0Ah,0Bh,0Ch,0Dh  ; row0: A  B  C  D
        DB 07h,08h,09h,0Eh  ; row1: 7  8  9  E
        DB 04h,05h,06h,0Fh  ; row2: 4  5  6  F
        DB 01h,02h,03h,10h  ; row3: 1  2  3  Enter
        DB 00h,11h,12h,0FFh ; row4: 0  F1 F2  (нет)

; ---- паттерны RAM-теста: значение + глиф ----
RAMPAT: DB 00h,3Fh          ; 00h -> "0000"
        DB 0FFh,71h         ; FFh -> "FFFF"
        DB 55h,6Dh          ; 55h -> "5555"
        DB 0AAh,77h         ; AAh -> "AAAA"

TXBAN:  DB 0Dh,0Ah,'ABCdE o5ks41f (UART 1M / RX 4800)',0Dh,0Ah,'>',00h
TXCRLF: DB 0Dh,0Ah,00h
TXOK:   DB ' OK',0Dh,0Ah,'>',00h
TXERR:  DB ' ERR',0Dh,0Ah,'>',00h
TXHELP: DB 'Cmd: D [addr [len]] / E addr bb.. / G [addr] / F / :HEX',0Dh,0Ah,00h

; =====================================================================
; СИСТЕМА ТАЙМЕРА 512 мкс: TMOFF/TMON + TMISR + слоты
; =====================================================================
        ORG 0100h

; ---------------------------------------------------------------------
; TMOFF: ТИШИНА слот-системы. DI + полные маски (SIM 1Fh = MSE+M7.5
; +M6.5+M5.5 + сброс защёлки RST 7.5). Фронты тика продолжают
; заряжать защёлку, но ЦП не трогают. Вызывается на входе B/F/GO/дампа.
; Портит A.
; ---------------------------------------------------------------------
TMOFF:  DI
        MVI A,SIM_FULL
        SIM
        RET

; ---------------------------------------------------------------------
; TMON: ПУСК слот-системы (START, выход из B/F, MONRET). Чистит
; состояние ISR, снимает маску 7.5, EI.
; ---------------------------------------------------------------------
TMON:   DI
        MVI A,SIM_FULL      ; маски + сброс защёлки (гасим чужие фронты)
        SIM
        XRA A
        STA SNDST           ; тон off
        STA DPIDX           ; фаза регенерации/колонка 0
        STA KRAW0           ; сырой образ клавиатуры - в ноль
        STA KRAW1
        STA KRAW2
        STA KRAW3
        MVI A,SIM_RUN       ; MSE=1, M7.5=0 (7.5 разрешён), 6.5/5.5 masked
        SIM
        EI
        RET

; ---------------------------------------------------------------------
; TMISR: RST 7.5 = фронт таймера 512 мкс. Каждый вход = слот: скан
; 1 колонки + регенерация 1 разряда (каденция слота 512 мкс, обход
; дисплея/клавиатуры ~2 мс; слот ~530T ~ 170 мкс = 33% одного тика,
; запас до следующего фронта 342 мкс - ГАРАНТИЯ нет перекрытия).
; Выходит с EI (тик 512 мкс >> длительность ISR - дисциплины TMIARM
; НЕ НУЖНА, маска в конце НЕ ставится). E не сохраняем - главный цикл
; его не держит (наследие v2.0.1).
; ---------------------------------------------------------------------
TMISR:  PUSH PSW
        PUSH B
        PUSH D
        PUSH H
        CALL KSCOL          ; скан колонки (колонка = фаза DPIDX)
        CALL REFRESH        ; регенерация разряда (фаза ++ внутри)
        POP H
        POP D
        POP B
        POP PSW
        EI
        RET

; ---------------------------------------------------------------------
; KSCOL: скан ОДНОЙ колонки (вызывается из ISR). Колонка = текущая
; фаза DPIDX. Сырой образ рядов (биты 0-4) -> KRAW0..KRAW3[колонка].
; Портит A/B/C/D/H/L (в ISR - под PUSH B/D/H). Колонка на выходе
; погашена (разряд погашен до чтения - не светится).
; ---------------------------------------------------------------------
KSCOL:  LDA DPIDX
        ANI 03h
        MOV B,A             ; B = индекс колонки
        MVI C,0
        LXI H,BITTBL
        DAD B               ; HL = BITTBL + колонка
        MOV D,M             ; D = бит колонки (01/02/04/08)
        LXI H,KRAW0
        DAD B               ; HL = KRAW0 + колонка
        MOV A,D
        CMA                 ; A = ~бит -> активный разряд 0 (dig[i]=0)
        ANI 0Fh             ; только разряды (D7 порта 02h не трогаем)
        OUT DIGP            ; колонка заведена (dig[i]=0 -> col[i]='1')
        CALL SETTLE
        IN  KBP             ; D5=tx_ready, D4..D0 = ряды активной колонки
        ANI 1Fh             ; (маскируем tx_ready D5)
        MOV M,A             ; KRAW[колонка] = сырой образ рядов
        MVI A,0Fh           ; колонки off (все разряды погашены)
        OUT DIGP
        RET

; ---------------------------------------------------------------------
; SETTLE: пауза ~26 мкс (установка рядов после заведения колонки).
; Портит A/B/C. H/L НЕ ТРОГАЕТ (нужно KSCOL).
; ---------------------------------------------------------------------
SETTLE: LXI B,3
STL:    DCX B
        MOV A,B
        ORA C
        JNZ STL
        RET

; ---------------------------------------------------------------------
; REFRESH: один слот регенерации. ГАШЕНИЕ -> РАЗРЯД -> ГЛИФ.
; DIGIMG[DPIDX] на разряд DPIDX, фаза ++ mod 4. Тон (SNDST.0) - прямой
; бит D7 порта 04h из главного цикла (TICKON), здесь не трогаем.
; Портит A/B/C/H/L.
; ---------------------------------------------------------------------
REFRESH: LDA DPIDX
        MOV C,A             ; C = индекс 0..3
        MVI B,0
        LXI H,BITTBL
        DAD B
        MOV B,M             ; B = бит разряда (01,02,04,08)
        LXI H,DIGIMG        ; HL = DIGIMG + DPIDX (цикл вместо ADD)
RFIL:   MOV A,C
        ORA A
        JZ RFGD
        INR L
        DCR C
        JMP RFIL
RFGD:   MOV C,M             ; C = глиф разряда (прямой: 1 = горит)
        MVI A,0FFh
        OUT SEGP            ; (1) гашение: все сегменты off (активный 0)
        MOV A,B
        CMA                 ; A = ~бит -> разряд dig[i]=0 (активный)
        ANI 0Fh
        OUT DIGP            ; (2) разряд включён (сегменты погашены)
        MOV A,C
        CMA                 ; глиф прямой (1=горит) -> инверсия под активный 0
        OUT SEGP            ; (3) зажгли глиф нового разряда
        LDA DPIDX
        INR A
        ANI 03h
        STA DPIDX
        RET

; ---------------------------------------------------------------------
; TICKON: короткий тик подтверждения клавиши ~15 мс. Квадрат ~500 Гц
; вручную битом D7 порта 04h (SND прямой; ISR слоты продолжаются -
; дисплей жив). Портит A/B/C/H.
; ---------------------------------------------------------------------
TICKON: MVI H,TQ_MS         ; 15 мс
        MVI A,80h
        STA SNDST           ; (маркер не используется - держим для отладки)
TKL:    MVI A,80h           ; SND on
        OUT KBP
        CALL DLMS
        XRA A               ; SND off
        OUT KBP
        CALL DLMS
        DCR H
        JNZ TKL
        XRA A
        STA SNDST
        RET

; ---------------------------------------------------------------------
; GLOOK: A = тетрада 0..F -> A = глиф (GTBL). Портит A/B/C/H/L.
; ---------------------------------------------------------------------
GLOOK:  MOV C,A
        MVI B,0
        LXI H,GTBL
        DAD B
        MOV A,M
        RET

; ---------------------------------------------------------------------
; REDRAW: пересобрать DIGIMG[0..3] по состоянию. Меню: "ABCdE"-глифы
; задаются напрямую; адрес: тетрады вдвигаются справа; код: тетрады
; байта; просмотр/показ: байт/адрес на 4 разрядах.
; Портит A/B/C/D/H/L (D - рабочий в RDV/RDW; ISR сохраняет D).
; ---------------------------------------------------------------------
REDRAW: LDA STATE
        ORA A
        JZ RDM
        CPI 01h
        JZ RDA
        CPI 03h
        JZ RDV
        CPI 04h
        JZ RDW
        ; ---- ST_PROG: тетрады байта в правых разрядах ----
        XRA A
        STA DIGIMG3
        STA DIGIMG2
        STA DIGIMG1
        STA DIGIMG0
        LDA BDCNT
        CPI 02h
        JC RDPR0            ; <2 - старшая тетрада пуста
        LDA BF1
        CALL GLOOK
        STA DIGIMG1
RDPR0:  LDA BDCNT
        ORA A
        JZ RDRE             ; 0 - младшая тоже пуста
        LDA BF0
        CALL GLOOK
        STA DIGIMG0
        JMP RDRE
RDV:    LDA ADDRH           ; ---- ST_VIEW: байт [ADDR] в правых разрядах ----
        MOV H,A
        LDA ADDRL
        MOV L,A             ; HL = ADDR
        MOV A,M             ; A = [ADDR]
        MOV D,A             ; D = байт (GLOOK портит B)
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh             ; старшая тетрада
        CALL GLOOK
        STA DIGIMG1
        MOV A,D
        ANI 0Fh             ; младшая тетрада
        CALL GLOOK
        STA DIGIMG0
        XRA A
        STA DIGIMG3
        STA DIGIMG2
        JMP RDRE
RDW:    LDA ADDRH           ; ---- ST_SHOW: ADDR на 4 разрядах ----
        MOV D,A             ; D = старший байт
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL GLOOK
        STA DIGIMG3
        MOV A,D
        ANI 0Fh
        CALL GLOOK
        STA DIGIMG2
        LDA ADDRL
        MOV D,A
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL GLOOK
        STA DIGIMG1
        MOV A,D
        ANI 0Fh
        CALL GLOOK
        STA DIGIMG0
        JMP RDRE
RDM:    MVI A,77h           ; 'A'
        STA DIGIMG3
        MVI A,7Ch           ; 'b'
        STA DIGIMG2
        MVI A,39h           ; 'C'
        STA DIGIMG1
        MVI A,79h           ; 'E'
        STA DIGIMG0
        JMP RDRE
RDA:    XRA A               ; ---- ST_ADDR: последняя тетрада справа ----
        STA DIGIMG3
        STA DIGIMG2
        STA DIGIMG1
        STA DIGIMG0
        LDA ADCNT
        CPI 01h
        JC RDRE             ; 0 тетрад - всё пусто
        LDA AF0
        CALL GLOOK
        STA DIGIMG0
        LDA ADCNT
        CPI 02h
        JC RDRE
        LDA AF1
        CALL GLOOK
        STA DIGIMG1
        LDA ADCNT
        CPI 03h
        JC RDRE
        LDA AF2
        CALL GLOOK
        STA DIGIMG2
        LDA ADCNT
        CPI 04h
        JC RDRE
        LDA AF3
        CALL GLOOK
        STA DIGIMG3
RDRE:   RET

; =====================================================================
; UART-канал: передача OUT 08h @1M (tx_ready = IN 04h D5),
; приём RIM/SID @4800
; =====================================================================

; ---------------------------------------------------------------------
; TXBYTE: A = байт -> UART 1 Мбод 8N1. Ожидает tx_ready (IN 04h D5=1;
; запись при busy аппаратно отбрасывается). Портит PSW.
; ---------------------------------------------------------------------
TXBYTE: PUSH PSW
TXB1:   RIM                 ; попутный опрос RX: старт-бит во время
        ANI 80h             ; ожидания tx_ready ловится здесь (цикл
        JZ TXBGOT           ; ~54T: окно старт-бита 649T = 12 опросов)
        IN  KBP             ; D5 = tx_ready
        ANI 20h
        JZ TXB1
        POP PSW
        OUT TXP
        RET
; старт-бит во время ожидания готовности UART: байт уходит ПОСЛЕ
; (tx_ready почти всегда уже 1); снимаем PUSH и уходим в приём.
TXBGOT: POP PSW
        JMP TERM_POLL

; ---------------------------------------------------------------------
; TXSTR: HL = строка с нулевым завершителем -> UART. Портит A/HL/PSW.
; ---------------------------------------------------------------------
TXSTR:  MOV A,M
        ORA A
        RZ
        CALL TXBYTE
        INX H
        JMP TXSTR

; ---------------------------------------------------------------------
; TXHEX8: A = байт -> два HEX-символа в UART. Портит A/PSW.
; ---------------------------------------------------------------------
TXHEX8: PUSH PSW
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL NIB2A
        CALL TXBYTE
        POP PSW
        ANI 0Fh
        CALL NIB2A
        CALL TXBYTE
        RET

NIB2A:  CPI 0Ah
        JC N2A1
        ADI 'A'-0Ah
        RET
N2A1:   ADI '0'
        RET

; ---------------------------------------------------------------------
; PAUSE: пауза D итераций по 4,5 мкс (DCR+JNZ = 14T @3,125 МГц).
; ---------------------------------------------------------------------
PAUSE:  DCR D
        JNZ PAUSE
        RET

; ---------------------------------------------------------------------
; RXD: приём байта SID 4800 8N1. Выход: C = байт, CY = 0 ОК / CY = 1
; обрыв кадра (стоп-бит = 0). Портит A/B/C/D. Вызывается ТОЛЬКО под
; TMOFF (маска + DI: джиттера нет). Главный цикл НЕ вызывает.
; ---------------------------------------------------------------------
RXD:    MVI B,08h
RXW:    RIM                 ; A7 = SID (I7.5-защёлка таймера в A6 НЕ должна
        ANI 80h             ; мешать: маскируем до знакового бита)
        JNZ RXW             ; '1' (покой) - ждать старт-бит
        MVI D,RXHB          ; полбита - в середину старт-бита
        CALL PAUSE
        RIM                 ; подтвердить старт-бит
        ANI 80h
        JNZ RXW             ; '1' - ложный старт, ждать заново
        MVI C,00h
        MVI E,08h           ; счётчик битов (B занят битом - v4.04-схема)
        MVI D,RXFB          ; бит - в середину D0
        CALL PAUSE
RXL:    RIM                 ; A7 = SID - центр очередного бита
        ANI 80h
        MOV B,A             ; B = 0x80 * бит
        MOV A,C
        RAR                 ; C >> 1 (CY=0 от ANI)
        ORA B               ; вставить бит сверху (LSB-first)
        MOV C,A
        MVI D,RXFB
        CALL PAUSE
        DCR E
        JNZ RXL
        RIM                 ; линия = середина стоп-бита
        ANI 80h
        JZ RXBAD            ; стоп-бит = 0 - обрыв кадра
        ORA A               ; CY = 0
        RET                 ; C = байт, CY = 0
RXBAD:  STC
        RET                 ; CY = 1

; ---------------------------------------------------------------------
; NIB: A = ASCII-символ -> CY = 1 и A = тетрада 0-F ('0'-'9','A'-'F',
; 'a'-'f'), иначе CY = 0. Портит A.
; ---------------------------------------------------------------------
NIB:    SUI 30h
        JC NIBX             ; < '0'
        CPI 0Ah
        JC NIBOK            ; цифра 0..9
        SUI 07h             ; 'A'..'F' -> 10..15
        CPI 10h
        JNC NIB2            ; > 'F' - попробовать строчные a..f
        JMP NIBOK
NIB2:   SUI 20h
        CPI 10h
        JNC NIBX
        JMP NIBOK
NIBOK:  STC
        RET
NIBX:   ORA A               ; CY = 0
        RET

; ---------------------------------------------------------------------
; LSTAT: A = глиф -> статический дисплей (все 4 разряда, слот-система
; стоит под TMOFF). Для режимов загрузчика/RAM-теста/дампа.
; ---------------------------------------------------------------------
LSTAT:  PUSH B
        MOV B,A
        MVI A,0FFh
        OUT SEGP            ; гашение сегментов на время переключения
        XRA A
        OUT DIGP            ; все 4 разряда активны (dig=0000 -> кол. вкл)
        MOV A,B
        CMA                 ; глиф прямой -> инверсия под активный 0
        OUT SEGP            ; глиф на все разряды
        POP B
        RET

; ---------------------------------------------------------------------
; DLMS: пауза ~1,02 мс (K_MS=130 итераций 24T @320 нс).
; Портит A/B/C. H/L целы. Слоты идут (ISR жив).
; ---------------------------------------------------------------------
DLMS:   LXI B,K_MS
DLS1:   DCX B
        MOV A,B
        ORA C
        JNZ DLS1
        RET

; ---------------------------------------------------------------------
; LDSUM: LSUM += B (mod 256). Портит A.
; ---------------------------------------------------------------------
LDSUM:  PUSH PSW
        LDA LSUM
        ADD B
        STA LSUM
        POP PSW
        RET

; ---------------------------------------------------------------------
; LDBEEP: длинный сигнал ~0,3 с (бит D7 порта 04h вручную; в B/F 7.5
; замаскирован (TMOFF) - ISR не пишет порты, конфликта нет).
; Портит A/B/C/D.
; ---------------------------------------------------------------------
LDBEEP: MVI D,150
LDB1:   MVI A,80h           ; SND on
        OUT KBP
        CALL DLMS
        XRA A               ; SND off
        OUT KBP
        CALL DLMS
        DCR D
        JNZ LDB1
        RET

; =====================================================================
; LOADM: Intel HEX загрузчик (кнопка B / авто ':'). Приём SID 4800 8N1.
; Вход с TMOFF (7.5 замаскирован, DI). Формат: :nnaaaatt[dd...]cc,
; cc = (-сумма байт) mod 256. Статический дисплей 'L'; адрес записи
; живёт в ADDRH/L. Запись только в ОЗУ (A15=1): ROM-окно = ошибка EEEE.
; Выход: EOF (type 01) -> тик и меню; ошибка -> EEEE + сигнал.
; NOTE: LACC/LNIB/LBPC/LSUM/LTY = клетки FFFB-FFFF, шара с KRAW -
; в B маски стоят (TMOFF), конфликта нет; TMON чистит KRAW.
; ---------------------------------------------------------------------
LOADM:  XRA A
        STA LST             ; ждём ':' (XSSEQ=0 - рестарт потока клиента)
        STA LACC            ; накопитель тетрад с нуля
        MVI A,38h           ; 'L'
        CALL LSTAT
LDLP:   CALL RXD            ; C = байт, CY = ошибка кадра
        JC LDERR
        MOV A,C
        CPI ':'
        JZ LDNEW            ; начало записи
        CALL NIB            ; тетрада?
        JNC LDLP            ; прочее (\r\n и т.п.) - пропустить
        MOV E,A             ; E = тетрада (7.5 замаскирован - E свободен)
        LDA LACC
        RLC
        RLC
        RLC
        RLC                 ; накопитель << 4
        ORA E
        STA LACC
        LDA LNIB
        DCR A
        STA LNIB
        JNZ LDLP            ; байт поля ещё не собран
        ; --- байт поля собран - применить по состоянию ---
        LDA LACC
        MOV B,A             ; B = байт
        XRA A
        STA LACC            ; накопитель очищен к следующему байту
        LDA LST
        ORA A
        JZ LDLP             ; байт вне записи - игнор
        DCR A
        JZ LDCNT            ; 1 = count
        DCR A
        JZ LDADR            ; 2 = addr
        DCR A
        JZ LDTYP            ; 3 = type
        DCR A
        JZ LDDAT            ; 4 = data
        JMP LDCHK           ; 5 = checksum
LDCNT:  MOV A,B
        STA ADCNT           ; сколько байт данных в записи
        CALL LDSUM
        MVI A,02h           ; поле addr: 4 тетрады = 2 байта
        STA LST
        STA LBPC
        STA LNIB
        JMP LDLP
LDADR:  MOV A,B
        STA LTY             ; временно: тип ещё не читался
        LDA LBPC
        CPI 02h
        JNZ LDAD1
        LDA LTY
        STA ADDRH           ; старший байт адреса (big-endian)
        MVI A,01h
        STA LBPC
        CALL LDSUM
        JMP LDLP
LDAD1:  LDA LTY
        STA ADDRL           ; младший байт адреса
        CALL LDSUM
        MVI A,03h
        STA LST             ; type
        MVI A,01h
        STA LBPC
        MVI A,02h
        STA LNIB
        JMP LDLP
LDTYP:  MOV A,B
        STA LTY
        CALL LDSUM
        LDA LTY
        CPI 01h
        JZ LDTYP1
        LDA ADCNT           ; type 00: данные
        STA LBPC
        MVI A,04h
        STA LST
        MVI A,02h
        STA LNIB
        JMP LDLP
LDTYP1: XRA A               ; type 01 (EOF): данных нет
        STA LBPC
        MVI A,05h
        STA LST
        MVI A,02h
        STA LNIB
        JMP LDLP
LDDAT:  LDA ADDRH
        ANI 80h             ; запись разрешена только в ОЗУ
        JZ LDERR            ; ROM-окно - ошибка
        LDA ADDRH
        MOV H,A
        LDA ADDRL
        MOV L,A
        MOV M,B             ; [ADDR] = байт (writeback CPLD)
        INX H
        MOV A,H
        STA ADDRH
        MOV A,L
        STA ADDRL
        CALL LDSUM
        LDA LBPC
        DCR A
        STA LBPC
        JNZ LDDAT2
        MVI A,05h           ; данные кончились - ждать checksum
        STA LST
        MVI A,02h
        STA LNIB
        JMP LDLP
LDDAT2: MVI A,02h
        STA LNIB
        JMP LDLP
LDCHK:  LDA LSUM            ; контрольная сумма записи
        ADD B               ; сумма всех байт + cc = 0 mod 256?
        JNZ LDERR
        LDA LTY
        CPI 01h
        JZ LDDONE           ; EOF - конец загрузки
        XRA A
        STA LST             ; ждём ':' следующей записи
        JMP LDLP
LDNEW:  MVI A,01h           ; ':' - новая запись
        STA LST
        MVI A,02h
        STA LNIB
        XRA A
        STA LSUM
        JMP LDLP
LDDONE: CALL TICKON         ; подтверждение успешной загрузки
        RET
LDERR:  MVI A,79h           ; 'E' -> дисплей EEEE
        CALL LSTAT
        CALL LDBEEP         ; длинный сигнал
        RET                 ; в меню (ADDRH/L = адрес сбоя, D = просмотр)

; =====================================================================
; RAMT: RAM-тест 8000h-FEE7h (кнопка F / команда F). 4 паттерна
; 00/FF/55/AA: заполнение + контроль побайтно. Статический дисплей =
; глиф паттерна. Сбой: ADDRH/L = адрес сбоя, EEEE + длинный сигнал.
; Успех: короткий тик. Вход с TMOFF: 7.5 замаскирован - ISR не толкает
; стек в диапазон теста, тест КРИСТАЛЬНО чистый.
; Портит всё (кроме клеток монитора).
; ---------------------------------------------------------------------
RAMT:   LXI H,RAMPAT        ; HL = текущая пара (value+glyph)
        MVI C,04h           ; 4 паттерна
RMT0:   MOV A,M             ; A = значение паттерна
        MOV E,A
        PUSH H              ; указатель пары - на стек
        INX H
        MOV A,M             ; глиф паттерна
        CALL LSTAT          ; статический дисплей
        MOV A,E
        LXI H,8000h
RMF:    MOV M,A             ; заполнение
        INX H
        MOV A,H
        CPI 0FEh            ; до FEE7h включительно
        JNZ RMF
        MOV A,L
        CPI 0E7h
        JNZ RMF
        LXI H,8000h
RMV:    MOV A,M             ; контроль
        CMP E
        JNZ RMBAD
        INX H
        MOV A,H
        CPI 0FEh
        JNZ RMV
        MOV A,L
        CPI 0E7h
        JNZ RMV
        POP H               ; HL = пара паттерна
        INX H
        INX H               ; следующая пара
        DCR C
        JNZ RMT0
        CALL TICKON         ; ОК
        RET
RMBAD:  SHLD ADDRL          ; ADDRH/L = адрес сбоя
        POP H               ; снять указатель пары (баланс стека)
        MVI A,79h           ; 'E' -> EEEE
        CALL LSTAT
        CALL LDBEEP
        RET

; =====================================================================
; XSTREAM: ЭКРАН -> UART 1 М (пейсинг = поллинг tx_ready IN 04h D5)
; =====================================================================
; ---------------------------------------------------------------------
; XSINIT (из START, только холодный старт): демо-экран в B000h, SEQ=0.
; Мониторные переменные не трогаются; B000-B7CF - пользовательская
; область: любая программа может рисовать туда текст/графику.
; ---------------------------------------------------------------------
XSINIT: CALL XBLANK
        LXI H,XTBL
XSI1:   MOV E,M             ; DE = адрес назначения
        INX H
        MOV D,M
        INX H               ; HL -> src_lo
        MOV A,D             ; конец таблицы (dst == 0000)?
        ORA E
        JZ XSI3
        MOV C,M             ; BC = адрес строки (источник)
        INX H
        MOV B,M
        INX H               ; HL -> следующая запись
        PUSH H              ; указатель следующей записи -> стек
        MOV H,B
        MOV L,C
        CALL XCPY           ; ASCIZ [HL] -> [DE], 0 = конец
        POP H
        JMP XSI1
XSI3:   XRA A
        STA XSSEQ
        RET

XBLANK: LXI H,XBUF          ; 2000 пробелов
        LXI B,2000
XB1:    MVI A,20h
        MOV M,A
        INX H
        DCX B
        MOV A,B
        ORA C
        JNZ XB1
        RET

XCPY:   MOV A,M             ; ASCIZ: [HL]->[DE], 0 = конец
        ORA A
        RZ
        STAX D
        INX H
        INX D
        JMP XCPY

; ---------------------------------------------------------------------
; XSEND: кадр XSTREAM в UART: A5 5A [SEQ] + 2000 Б из XBUF.
;   Сохраняет PSW/B/D/H. Пейсинг - ПОЛЛИНГ tx_ready (IN 04h D5) в
;   TXBYTE: цикл IN+ANI+JZ ~35T @3,125 МГц = 11,2 мкс >= 10 мкс
;   байта 1М - почти без ожидания; ISR-вставки удлиняют гэпы (ноль
;   отбросов TX). Кадр ~22 мкс/Б x 2003 ~ 44 мс (~23 FPS).
; ---------------------------------------------------------------------
XSEND:  PUSH PSW
        PUSH B
        PUSH D
        PUSH H
        CALL XUPDCTR        ; живой счётчик SEQ в демо-экран
        MVI A,0A5h
        CALL TXBYTE
        MVI A,05Ah
        CALL TXBYTE
        LDA XSSEQ
        CALL TXBYTE
        INR A
        STA XSSEQ           ; SEQ++ mod 256
        LXI H,XBUF          ; HL = экран
        LXI B,2000          ; 2000 байт
XSOUT:  MOV A,M
        CALL TXBYTE
        RIM                 ; опрос RX между байтами кадра (11 мкс окно:
        ANI 80h             ; старт-бит 208 мкс - 18 выборок за кадр
        JZ XSGOT            ; A7=0 (старт-бит) - абортировать кадр
        INX H
        DCX B
        MOV A,B
        ORA C
        JNZ XSOUT
XSDONE:  POP H
        POP D
        POP B
        POP PSW
        RET
; старт-бит пойман в середине кадра: слоты уже остановлены? НЕТ:
; маска 7.5 стоит как была (ISR жив). Пеерходим к приёму: восстановить
; стек кадра и уйти в TERM_POLL.
XSGOT:  POP H
        POP D
        POP B
        POP PSW
        JMP TERM_POLL

; ---------------------------------------------------------------------
; XUPDCTR: живой счётчик SEQ (hex, 2 цифры) в демо-экран, строка 22,
; колонки 4-5 - доказательство живого потока в клиенте.
; ---------------------------------------------------------------------
XUPDCTR: PUSH H
        LDA XSSEQ
        MOV C,A
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL XHEX
        STA XSCNT
        MOV A,C
        ANI 0Fh
        CALL XHEX
        STA XSCNT+1
        POP H
        RET

XHEX:   ADI '0'
        CPI 3Ah
        JC XHX1
        ADI 07h
XHX1:   RET

; ---- демо-экран (ASCII; NUL-конец; <= 80 символов на строку) ----
S_T0:   DB 'monitor_ABCdE o5ks41f - 80x25 SCREEN B000h-B7CFh -> UART 1000000 8N1',0
S_T1:   DB 'FRAME: A5 5A [SEQ] + 2000 BYTES (ROW-MAJOR 80x25 / CP1251 AT PC CLIENT)',0
S_T2:   DB 'TICK: RST 7.5 = timer_div256 512 US (o5ks41f) - ISR SLOTS EVERY 512 US',0
S_T3:   DB 'MONITOR: A=ADDR C=CODE D=VIEW E=RUN B=HEX LOAD F=RAM TEST F1=MENU',0
S_T4:   DB 'WRITE YOUR TEXT INTO B000h..B7CFh - THIS WINDOW IS THE PC SCREEN',0
S_T5:   DB 'SEQ:__ FRAME ~44 MS POLL-TXRDY | REGEN+SCAN IN ISR - SLOTS 512 US',0
XTBL:   DW XBUF, S_T0       ; строка 0
        DW XBUF+00A0h, S_T1 ; строка 2
        DW XBUF+00F0h, S_T2 ; строка 3
        DW XBUF+0280h, S_T3 ; строка 5
        DW XBUF+0320h, S_T4 ; строка 6
        DW XBUF+06E0h, S_T5 ; строка 22 (счётчик SEQ живой, кол. 4-5)
        DW 0000h, 0000h     ; конец таблицы

; =====================================================================
; MAIN: старт, главный цикл, клавиатура, GO
; =====================================================================
START:  DI
        LXI SP,SP0
        MVI A,80h           ; адрес по умолчанию 8000h (начало ОЗУ)
        STA ADDRH
        XRA A
        STA ADDRL
        CALL XSINIT         ; демо-экран B000h, SEQ = 0
MAIN2:  XRA A
        OUT SEGP            ; дисплей погашен
        OUT DIGP            ; разряды off
        STA SNDST
        STA ADCNT
        STA BDCNT
        STA DPIDX
        STA STATE           ; ST_MENU
        STA PREVST
        CALL REDRAW         ; глифы меню (ISR зажжёт)
        LXI H,TXBAN         ; баннер в UART 1М (терминал ПК на 1М)
        CALL TXSTR
        CALL TMON           ; ПУСК слот-системы (EI внутри)

; ---- главный цикл: слоты ведут дисплей/скан (ISR 512 мкс), цикл
;      декодирует клавиатуру, принимает терминал 4800 и льёт кадры ----
SCAN:   LDA KRAW0           ; есть ли нажатие (образ ISR)?
        MOV C,A
        LDA KRAW1
        ORA C
        MOV C,A
        LDA KRAW2
        ORA C
        MOV C,A
        LDA KRAW3
        ORA C               ; A/C = ИЛИ колонок (0 = нажатий нет)
        JNZ KDEC            ; нажатие - декодировать
        CALL TERM_POLL      ; терминал 4800: ждёт старт-бит (быстро)
        CALL XSEND          ; нажатий и команды нет - кадр xstream в UART
        JMP SCAN            ; (пульки не нужны: ISR живёт на 512 мкс фронтах)
KDEC:   LXI H,KRAW0         ; ---- декод: колонка C_idx, ряд = бит ----
        MVI C,0             ; C = индекс колонки 0..3
KDL:    MOV A,M
        ORA A
        JNZ KDH
        INX H
        INR C
        MOV A,C
        CPI 04h
        JNZ KDL
        JMP SCAN            ; (не бывает: OR ненулевой - защита)
KDH:    MOV B,A             ; B = образ рядов колонки C
        MVI D,0             ; D = номер ряда
KH1:    MOV A,B
        RRC
        MOV B,A
        JC KH2
        INR D
        JMP KH1
KH2:    MOV A,D             ; код = KEYTBL[row*4+col]
        RLC                 ; row*4 (row<=4 -> 0..16, БЕЗ ANI - ряд 4
        RLC                 ;  = 10h, клавиши 0/F1/F2; ANI убил бы ряд 4)
        ORA C
        MOV C,A
        MVI B,0
        LXI H,KEYTBL
        DAD B
        MOV A,M
        CPI 0FFh
        JZ KRL              ; пустая позиция матрицы - к отпусканию
        CALL DISPATCH
        ; ---- ожидание отпускания + дебаунс (KRAW живой - ISR сканит) ----
KRL:    LDA KRAW0
        MOV C,A
        LDA KRAW1
        ORA C
        MOV C,A
        LDA KRAW2
        ORA C
        MOV C,A
        LDA KRAW3
        ORA C
        ORA A
        JNZ KRL             ; ждём отпускания (дисплей/скан идут в ISR)
        MVI H,TQ_MS         ; 15 мс дебаунс отпускания
KST:    CALL DLMS
        DCR H
        JNZ KST
        JMP SCAN

; ---------------------------------------------------------------------
; TERM_POLL: опрос терминала 4800 в главном цикле. RIM ждёт старт-бит;
; если линия в покое (RIM A7=1) - быстрый выход (RIM 4T + JM 10T =
; 14T на проход: главный цикл не затыкается). Старт-бит -> TMOFF и
; приём БЕЗ джиттера (как v4.04, но по готовности - маска у нас уже
; стоит на 6.5/5.5, 7.5 маскируем СЮДА на время приёма байта: слоты
; встают на ~10 мс кадра - допустимо, дисплей гаснет на время команды).
; Приём: первый байт -> если ':' сразу HEX-поток; иначе строка в
; HEXBUF до CR, потом PARSE. Эхо каждого байта - UART 1М (TXBYTE).
; Выход: TMON (слоты снова идут). Портит всё; вызывается ТОЛЬКО когда
; клавиатура свободна (KRAW == 0).
; ---------------------------------------------------------------------
TERM_POLL: RIM                 ; A7 = SID (0 = старт-бит)
        ANI 80h
        RNZ                ; A7=1 (покой) - быстрый выход
        ; ---- старт-бит пойман: тишина для приёма ----
        CALL TMOFF          ; DI + SIM 1Fh (маски + сброс защёлки)
        MVI D,RXHBT         ; полбита МИНУС путь детекта (~50 мкс)
        CALL PAUSE
        RIM
        ANI 80h
        JNZ TPQUIT         ; '1' - ложный старт (проверка не прошла)
        MVI C,00h
        MVI E,08h           ; счётчик битов (B занят битом - v4.04-схема)
        MVI D,RXFB          ; бит - в середину D0
        CALL PAUSE
TPL:    RIM                 ; A7 = SID - центр очередного бита
        ANI 80h
        MOV B,A             ; B = 0x80 * бит
        MOV A,C
        RAR                 ; C >> 1 (CY=0 от ANI)
        ORA B               ; вставить бит сверху (LSB-first)
        MOV C,A
        MVI D,RXFB
        CALL PAUSE
        DCR E
        JNZ TPL
        RIM                 ; стоп-бит
        ANI 80h
        JZ TPQUIT           ; обрыв кадра - выйти (тишина сохранена)
        ; ---- байт в C: эхо в UART 1М ----
        PUSH B
        PUSH PSW
        MOV A,C
        CALL TXBYTE
        POP PSW
        POP B
        MOV A,C
        CPI ':'
        JZ TPHEX            ; Intel HEX-поток (первый ':' принят)
        CPI 0Dh
        JZ TPEND            ; пустой Enter
        CPI 0Ah
        JZ TPQUIT
        ; ---- строка команды в HEXBUF ----
        LXI H,HEXBUF
        MOV M,A
        INX H
TPLOOP: CALL RXD            ; дальнейший приём - как v2.0.1 RXD
        JC TPERR
        MOV A,C
        CPI 0Dh
        JZ TPEND
        CPI 0Ah
        JZ TPLOOP
        CPI 08h             ; Backspace
        JZ TPBS
        CPI 7Fh             ; Delete
        JZ TPBS
        MOV M,A
        INX H
        PUSH B
        PUSH PSW
        MOV A,C
        CALL TXBYTE         ; эхо
        POP PSW
        POP B
        MOV A,L
        CPI 7Eh
        JNZ TPLOOP
        JMP TPEND
TPBS:   MOV A,L
        ORA A
        JZ TPLOOP
        DCX H
        PUSH PSW
        MVI A,08h           ; BS SP BS эхо
        CALL TXBYTE
        MVI A,' '
        CALL TXBYTE
        MVI A,08h
        CALL TXBYTE
        POP PSW
        JMP TPLOOP
TPEND:  MVI M,00h           ; завершитель
        PUSH H
        LXI H,TXCRLF
        CALL TXSTR
        POP H
        CALL PARSECMD       ; разбор команды (тишина ещё стоит)
        LDA GOFLG           ; G-команда: запуск после ре-пуска слотов
        ORA A
        JZ TPNOGO
        XRA A
        STA GOFLG
        CALL TMON           ; слоты снова идут (EI внутри)
        JMP KGO             ; GO (TMOFF внутри сам поставит)
TPNOGO: CALL TMON           ; слоты снова идут (EI внутри)
        RET
TPHEX:  CALL LOADM          ; дальнейший поток - как кнопка B (тишина стоит)
        CALL TMON
        RET
TPERR:  LXI H,TXERR
        CALL TXSTR
TPQUIT: CALL TMON           ; ре-пуск слотов (EI внутри)
        RET

; =====================================================================
; PARSECMD: разбор команды из HEXBUF (вызывается под TMOFF - тишину
; держим на время исполнения: дамп/GO-подготовка без джиттера ISR
; в mem-циклах не критичны, но паразитные OUT DISPLAY из ISR во время
; TX не портят кадр - у нас ISR-слоты ПОРТОВ НЕ ПИШУТ под маской.
; Формально: под TMOFF ISR не работает вообще - окно чистое).
; ---------------------------------------------------------------------
PARSECMD: LXI H,HEXBUF
        CALL SKIPSP
        MOV A,M
        ORA A
        RZ
        CALL TOUP
        INX H               ; HL -> аргументы
        CPI 'D'
        JZ CMD_DUMP
        CPI 'E'
        JZ CMD_EDIT
        CPI 'G'
        JZ CMD_GO
        CPI 'F'
        JZ CMD_RAMT
        CPI 'H'
        JZ CMD_HELP
        CPI '?'
        JZ CMD_HELP
        LXI H,TXERR
        CALL TXSTR
        RET

CMD_HELP: LXI H,TXHELP
        CALL TXSTR
        MVI A,'>'
        CALL TXBYTE
        RET

; ---- D [addr [len]]: дамп по 16 байт в строку + ASCII ----
CMD_DUMP: CALL SKIPSP
        MOV A,M
        ORA A
        JZ CD_DEF          ; без аргументов - 16 байт с текущего ADDR
        CALL PARSE16       ; DE = начальный адрес
        JC CD_ERR
        MOV A,E
        STA ADDRL
        MOV A,D
        STA ADDRH
        CALL SKIPSP
        MOV A,M
        ORA A
        JZ CD_DEF          ; только адрес - длина 16
        CALL PARSE16       ; DE = длина
        JC CD_ERR
        MOV A,D
        ORA E
        JZ CD_ERR          ; нулевая длина недопустима
        MOV A,E
        STA DMPLENL
        MOV A,D
        STA DMPLENH
        JMP CD_START
CD_DEF: MVI A,10h
        STA DMPLENL
        XRA A
        STA DMPLENH
CD_START: LDA ADDRL
        MOV L,A
        LDA ADDRH
        MOV H,A            ; HL = текущий адрес дампа
CD_LINE: LDA DMPLENH       ; остались байты?
        MOV B,A
        LDA DMPLENL
        ORA B
        JZ CD_DONE
        MOV A,L            ; адрес начала строки
        STA DMPSTL
        MOV A,H
        STA DMPSTH
        ; DMPROW = min(16, LEN)
        LDA DMPLENH
        ORA A
        JNZ CD_ROW16
        LDA DMPLENL
        CPI 10h
        JNC CD_ROW16
        STA DMPROW
        JMP CD_PADR
CD_ROW16: MVI A,10h
        STA DMPROW
CD_PADR: MOV A,H          ; печать адреса "AAAA: "
        CALL TXHEX8
        MOV A,L
        CALL TXHEX8
        MVI A,':'
        CALL TXBYTE
        MVI A,' '
        CALL TXBYTE
        LDA DMPROW
        STA DMPCNT
CD_HEX: MOV A,M            ; HEX-байты
        INX H
        PUSH H
        CALL TXHEX8
        MVI A,' '
        CALL TXBYTE
        POP H
        LDA DMPCNT
        DCR A
        STA DMPCNT
        JNZ CD_HEX
        MOV A,L            ; продвинутый адрес -> ADDR
        STA ADDRL
        MOV A,H
        STA ADDRH
        ; добивка пробелами до 16 столбцов
        LDA DMPROW
        MOV B,A
        MVI A,10h
        SUB B
        JZ CD_SEP
        STA DMPCNT
CD_PAD: MVI A,' '
        CALL TXBYTE
        MVI A,' '
        CALL TXBYTE
        MVI A,' '
        CALL TXBYTE
        LDA DMPCNT
        DCR A
        STA DMPCNT
        JNZ CD_PAD
CD_SEP: MVI A,'|'         ; ASCII-колонка
        CALL TXBYTE
        MVI A,' '
        CALL TXBYTE
        LDA DMPSTL
        MOV L,A
        LDA DMPSTH
        MOV H,A
        LDA DMPROW
        STA DMPCNT
CD_ASC: MOV A,M
        INX H
        PUSH H
        CPI 20h
        JC CD_DOT
        CPI 7Fh
        JNC CD_DOT
        JMP CD_OUT
CD_DOT: MVI A,'.'
CD_OUT: CALL TXBYTE
        POP H
        LDA DMPCNT
        DCR A
        STA DMPCNT
        JNZ CD_ASC
        LXI H,TXCRLF
        CALL TXSTR
        ; LEN -= ROW (16-битное вычитание)
        LDA DMPROW
        MOV B,A
        LDA DMPLENL
        SUB B
        STA DMPLENL
        JNC CD_NB
        LDA DMPLENH
        DCR A
        STA DMPLENH
CD_NB:  LDA ADDRL          ; HL = ADDR для следующей строки
        MOV L,A
        LDA ADDRH
        MOV H,A
        JMP CD_LINE
CD_DONE: CALL SHOWADDR      ; адрес на дисплей (клетки обновлены)
        MVI A,'>'
        CALL TXBYTE
        RET
CD_ERR: LXI H,TXERR
        CALL TXSTR
        RET

; ---- E addr bb [cc ...]: запись байт в ОЗУ ----
CMD_EDIT: CALL SKIPSP
        CALL PARSE16        ; DE = начальный адрес
        JC CD_ERR
        MOV A,E
        STA ADDRL
        MOV A,D
        STA ADDRH
        MVI C,00h           ; счётчик записанных байт
CE_LP:  CALL SKIPSP
        MOV A,M
        ORA A
        JZ CE_DONE
        CALL PARSE8         ; B = очередной байт
        JC CD_ERR
        MOV A,B
        STAX D
        LDAX D
        CMP B
        JNZ CD_ERR          ; ошибка записи (ROM или битое ОЗУ)
        INX D
        INR C
        JMP CE_LP
CE_DONE: MOV A,C
        ORA A
        JZ CD_ERR          ; ни одного байта - ошибка
        CALL SHOWADDR
        LXI H,TXOK
        CALL TXSTR
        RET

; ---- G [addr]: запуск программы ----
CMD_GO: CALL SKIPSP
        MOV A,M
        ORA A
        JZ CG_SET
        CALL PARSE16
        JC CD_ERR
        MOV A,E
        STA ADDRL
        MOV A,D
        STA ADDRH
CG_SET: MVI A,01h
        STA GOFLG
        RET

; ---- F: RAM-тест из терминала ----
CMD_RAMT: CALL RAMT           ; TMOFF уже стоит (тишина команды)
        JNZ CRT_FAIL
        LXI H,TXOK
        CALL TXSTR
        RET
CRT_FAIL: LXI H,TXERR
        CALL TXSTR
        RET

; ---------------------------------------------------------------------
; Парсеры: SKIPSP / TOUP / PARSE16 / PARSE8 / CHKHEX
; ---------------------------------------------------------------------
SKIPSP: MOV A,M
        CPI ' '
        RNZ
        INX H
        JMP SKIPSP

TOUP:   CPI 'a'
        RC
        CPI 'z'+1
        RNC
        SUI 20h
        RET

; DE = до 4 HEX-цифр по HL; CY=1 ошибка
PARSE16: LXI D,0000h
        MVI C,00h
P16_LP: MOV A,M
        CALL CHKHEX
        JC P16_END
        INX H
        INR C
        MOV B,A
        XCHG               ; сдвиг DE << 4 через HL
        DAD H
        DAD H
        DAD H
        DAD H
        MOV A,L
        ORA B
        MOV L,A
        XCHG
        JMP P16_LP
P16_END: MOV A,C
        ORA A
        JZ P16_ERR
        CPI 05h
        JNC P16_ERR
        ORA A               ; CY = 0
        RET
P16_ERR: STC
        RET

; B = 2 HEX-цифры по HL; CY=1 ошибка
PARSE8: MOV A,M
        CALL CHKHEX
        RC
        INX H
        RLC
        RLC
        RLC
        RLC
        ANI 0F0h
        MOV B,A
        MOV A,M
        CALL CHKHEX
        RC
        INX H
        ORA B
        MOV B,A
        ORA A
        RET

CHKHEX: CALL TOUP
        CPI '0'
        RC
        CPI '9'+1
        JC CH_DIG
        CPI 'A'
        RC
        CPI 'F'+1
        JNC CH_BAD
        SUI 'A'-10
        ORA A
        RET
CH_DIG: SUI '0'
        ORA A
        RET
CH_BAD: STC
        RET

; ---------------------------------------------------------------------
; SHOWADDR: ADDR на 4 разряда дисплея (обновить клетки DIGIMG).
; Портит A/B/C/D/H/L.
; ---------------------------------------------------------------------
SHOWADDR: LDA ADDRH
        MOV D,A
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL GLOOK
        STA DIGIMG3
        MOV A,D
        ANI 0Fh
        CALL GLOOK
        STA DIGIMG2
        LDA ADDRL
        MOV D,A
        RRC
        RRC
        RRC
        RRC
        ANI 0Fh
        CALL GLOOK
        STA DIGIMG1
        MOV A,D
        ANI 0Fh
        CALL GLOOK
        STA DIGIMG0
        MVI A,ST_SHOW
        STA STATE
        RET

HEXBUF  EQU 0FE00h          ; буфер строки команды (в ОЗУ, ниже стека)

; =====================================================================
; DISPATCH: обработка кода клавиши (A). F1 - глобально в меню,
; F2 - глобально показать адрес (повторное F2 - назад).
; Меню: A/C/D/E + B (загрузчик Intel HEX, TMOFF на входе) +
; F (RAM-тест, TMOFF на входе).
; ---------------------------------------------------------------------
DISPATCH: MOV C,A           ; C = КОД КЛАВИШИ (LDA STATE затирает A!)
        CPI K_F2
        JZ K_F2E
        CPI K_F1
        JZ K_F1E
        LDA STATE
        ORA A
        JZ DSM
        CPI 01h
        JZ DSA
        CPI 02h
        JZ DSP
        CPI 04h
        JZ DSW              ; показ адреса: прочие клавиши - игнор
        ; ================= ST_VIEW =================
DSV:    MOV A,C
        CPI K_ENT
        JZ VENT
        RET                 ; тетрады - игнор (режим только чтение)
VENT:   LDA ADDRL
        MOV L,A
        LDA ADDRH
        MOV H,A
        INX H               ; ADDR++
        MOV A,H
        STA ADDRH
        MOV A,L
        STA ADDRL
        CALL TICKON
        CALL REDRAW         ; следующий байт на дисплее
        RET
        ; ================= ST_PROG =================
DSP:    MOV A,C
        CPI K_ENT
        JZ PENT
        CPI 10h
        JC PDIG             ; 00h..0Fh - тетрада байта
        RET
PDIG:   MOV A,C
        MOV B,A
        LDA BF0
        STA BF1             ; сдвиг: BF1 = BF0
        MOV A,B
        STA BF0
        LDA BDCNT
        CPI 02h
        JNC PDS
        INR A
        STA BDCNT
PDS:    CALL TICKON
        CALL REDRAW
        RET
PENT:   LDA BDCNT
        ORA A
        JZ PIGN             ; пусто - игнор (без записи)
        LDA BF1
        RLC
        RLC
        RLC
        RLC
        MOV C,A
        LDA BF0
        ORA C               ; C = байт
        MOV C,A
        LDA ADDRH
        MOV H,A
        LDA ADDRL
        MOV L,A
        MOV M,C             ; [ADDR] = байт
        INX H               ; ADDR++
        MOV A,H
        STA ADDRH
        MOV A,L
        STA ADDRL
        XRA A
        STA BDCNT           ; поле гасится - ждём следующий байт
        CALL TICKON
        CALL REDRAW
PIGN:   RET
        ; ================= ST_ADDR =================
DSA:    MOV A,C
        CPI K_ENT
        JZ AENT
        CPI 10h
        JC ADIG             ; 00h..0Fh - тетрада адреса
        RET
ADIG:   MOV A,C
        MOV B,A
        LDA AF2
        STA AF3
        LDA AF1
        STA AF2
        LDA AF0
        STA AF1
        MOV A,B
        STA AF0
        LDA ADCNT
        CPI 04h
        JNC ADS
        INR A
        STA ADCNT
ADS:    CALL TICKON
        CALL REDRAW
        RET
AENT:   LDA ADCNT
        ORA A
        JZ AIGN            ; пусто - игнор
        LDA AF3
        RLC
        RLC
        RLC
        RLC
        MOV C,A
        LDA AF2
        ORA C
        STA ADDRH
        LDA AF1
        RLC
        RLC
        RLC
        RLC
        MOV C,A
        LDA AF0
        ORA C
        STA ADDRL
        XRA A
        STA STATE           ; в меню
        CALL TICKON
        CALL REDRAW
AIGN:   RET
        ; ================= ST_MENU =================
DSM:    MOV A,C             ; вернули код клавиши
        CPI 0Ah             ; 'A' - ввод адреса
        JZ KAD
        CPI 0Bh             ; 'B' - загрузчик Intel HEX
        JZ KLD
        CPI 0Ch             ; 'C' - ввод кода
        JZ KPR
        CPI 0Dh             ; 'D' - просмотр кода
        JZ KVD
        CPI 0Eh             ; 'E' - выполнить
        JZ KGO
        CPI 0Fh             ; 'F' - RAM-тест
        JZ KRAM
        RET                 ; остальные - игнор
KLD:    CALL TMOFF          ; ТИШИНА: RXD чист (маски+DI)
        CALL LOADM
        JMP K_F1E
KRAM:   CALL TMOFF          ; ТИШИНА: стек статичен - тест чист
        CALL RAMT
        JMP K_F1E
KAD:    MVI A,ST_ADDR
        STA STATE
        XRA A
        STA ADCNT
        CALL TICKON
        CALL REDRAW
        RET
KPR:    MVI A,ST_PROG       ; C: ввод кода
        STA STATE
        XRA A
        STA BDCNT
        CALL TICKON
        CALL REDRAW
        RET
KVD:    MVI A,ST_VIEW       ; D: просмотр кода
        STA STATE
        CALL TICKON
        CALL REDRAW
        RET
; ---- F2: показ адреса операций (глобально; повторное F2 - назад) ----
K_F2E:  LDA STATE
        CPI ST_SHOW
        JZ KF2B             ; уже показываем - вернуть прежний режим
        STA PREVST          ; запомнить, откуда пришли
        MVI A,ST_SHOW
        STA STATE
        CALL TICKON
        CALL REDRAW
        RET
KF2B:   LDA PREVST
        STA STATE
        CALL TICKON
        CALL REDRAW
        RET
DSW:    RET                 ; показ адреса: Enter/тетрады не действуют
K_F1E:  CALL TMON           ; реинициализация слот-системы (после B/F)
        XRA A
        STA STATE           ; меню (из любого режима)
        CALL TICKON
        CALL REDRAW
        RET
        ; ================= GO: запуск =================
KGO:    XRA A
        OUT SEGP            ; сегменты 0
        OUT DIGP            ; разряды off
        CALL TMOFF          ; маски+сброс защёлки: программа пользователя -
                            ; 100% ЦП; тики идут в замаскированную защёлку;
                            ; нужен тик - EI + SIM 0Eh (вектор 003Ch = TMISR)
        LXI SP,SP0
        LXI H,MONRET
        PUSH H              ; адрес возврата в монитор
        LDA ADDRH
        MOV H,A
        LDA ADDRL
        MOV L,A             ; HL = адрес запуска
        XRA A
        MOV B,A
        MOV C,A
        MOV D,A
        MOV E,A            ; регистры обнулены
        PCHL                ; ушли в программу пользователя
MONRET: DI
        LXI SP,SP0
        CALL TMON           ; слот-система заново (чистка KRAW/DPIDX/EI)
        ; ждём отпускания всех клавиш + дебаунс (KRAW живой)
MNR1:   LDA KRAW0
        MOV C,A
        LDA KRAW1
        ORA C
        MOV C,A
        LDA KRAW2
        ORA C
        MOV C,A
        LDA KRAW3
        ORA C
        ORA A
        JNZ MNR1
        MVI H,TQ_MS         ; 15 мс дебаунс
MNR3:   CALL DLMS
        DCR H
        JNZ MNR3
        JMP MAIN2           ; реинициализация, ADDR сохранён

; GOFLG: флаг запуска из терминала (G-команда) - в свободной клетке
GOFLG   EQU 0FFE1h          ; (ниже стека, вне диапазона RAMT)

        END
