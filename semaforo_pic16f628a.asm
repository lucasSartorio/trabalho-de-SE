; PORTB - Saidas:
;   RB0 = LED Verde
;   RB1 = LED Amarelo
;   RB2 = LED Vermelho
;   RB3 = Bit 0 (LSB) contagem regressiva binaria
;   RB4 = Bit 1
;   RB5 = Bit 2
;   RB6 = Bit 3
;   RB7 = Bit 4 (MSB)
;
; PORTA - Entradas:
;   RA1 = Botao Pedestre (pull-up, ativo em 0)
;   RA2 = Botao Reset    (pull-up, ativo em 0)

    LIST    p=16F628A
    #include <p16F628A.inc>

    ; Configuracao dos fuses
    __CONFIG _FOSC_INTOSCIO & _WDTE_OFF & _PWRTE_ON & _MCLRE_OFF & _BOREN_OFF & _LVP_OFF & _CPD_OFF & _CP_OFF

; ============================================================
; CONSTANTES
; ============================================================

; Tempos em segundos (1 tick = 1s via Timer1)
TEMPO_VERDE     EQU     9       ; 9 segundos fase verde
TEMPO_AMARELO   EQU     3       ; 3 segundos fase amarelo
TEMPO_VERMELHO  EQU     6       ; 6 segundos fase vermelho (normal)
TEMPO_VERM_EXT  EQU     9       ; 9 segundos fase vermelho (com extensao)

; Valor de recarga do Timer1 para 500ms
; Fosc = 4MHz (interno), prescaler 1:8
; 500ms = 500.000 ciclos / 8 = 62.500
; Recarga = 65536 - 62500 = 3036 = 0x0BDC
TMR1H_RELOAD    EQU     0x0B
TMR1L_RELOAD    EQU     0xDC

; Mascaras dos LEDs
LED_VERDE       EQU     b'00000001'   ; RB0
LED_AMARELO     EQU     b'00000010'   ; RB1
LED_VERMELHO    EQU     b'00000100'   ; RB2
MASK_LEDS_FASE  EQU     b'00000111'   ; RB0:RB2
MASK_CONTAGEM   EQU     b'11111000'   ; RB3:RB7

; Fases do semaforo
FASE_VERDE      EQU     0
FASE_AMARELO    EQU     1
FASE_VERMELHO   EQU     2

; Ciclos para ativar modo noturno
CICLOS_NOTURNO  EQU     3

; Debounce - numero de leituras para confirmar botao
DEBOUNCE_COUNT  EQU     5

; ============================================================
; RAM
; ============================================================

    CBLOCK 0x20
        fase_atual          ; Fase atual do semaforo (0=Verde, 1=Amarelo, 2=Vermelho)
        contador_seg        ; Contador de segundos da fase atual
        flag_extensao       ; Bit0=extensao pendente, Bit1=pedestre usou neste ciclo
        flag_modo_noturno   ; Flag: modo noturno ativo (0=nao, 1=sim)
        ciclos_sem_pedestre ; Contador de ciclos completos sem RA1
        tempo_vermelho_atual; Tempo vermelho a usar no ciclo atual (6 ou 9)
        tick_flag           ; Flag de tick de 1 segundo do Timer1
        debounce_ra1        ; Contador de debounce do botao RA1
        debounce_ra2        ; Contador de debounce do botao RA2
        estado_ant_ra1      ; Estado anterior confirmado de RA1
        estado_ant_ra2      ; Estado anterior confirmado de RA2
        botao_ra1_pressionado ; Flag: RA1 foi pressionado e confirmado neste ciclo
        botao_ra2_pressionado ; Flag: RA2 foi pressionado e confirmado
        temp_w              ; Temporario para salvar W na interrupcao
        temp_status         ; Temporario para salvar STATUS na interrupcao
        noturno_pisca_count ; Contador de ticks para piscar LED amarelo (500ms)
        noturno_pisca_flag  ; Estado atual do piscar noturno
    ENDC

; ============================================================
; VETOR DE RESET
; ============================================================
    ORG     0x0000
    GOTO    inicio

; ============================================================
; VETOR DE INTERRUPCAO
; ============================================================
    ORG     0x0004
    GOTO    isr

; ============================================================
; ROTINA DE INICIALIZACAO
; ============================================================
inicio
    ; Desabilitar comparadores - CMCON no Banco 0
    MOVLW   0x07
    MOVWF   CMCON               ; PORTA passa a ser digital

    ; Ir para Banco 1 para configurar TRIS
    BSF     STATUS, RP0         ; Banco 1

    ; Configurar PORTA: RA1 e RA2 como entradas, demais saidas
    MOVLW   b'00000110'         ; RA1=entrada, RA2=entrada
    MOVWF   TRISA

    ; Configurar PORTB: todos como saida
    CLRF    TRISB

    ; Voltar ao Banco 0
    BCF     STATUS, RP0         ; Banco 0

    ; Inicializar PORTB (tudo apagado)
    CLRF    PORTB

    ; Inicializar variaveis
    CLRF    fase_atual
    CLRF    flag_extensao
    CLRF    flag_modo_noturno
    CLRF    ciclos_sem_pedestre
    CLRF    tick_flag
    CLRF    debounce_ra1
    CLRF    debounce_ra2
    CLRF    botao_ra1_pressionado
    CLRF    botao_ra2_pressionado
    CLRF    noturno_pisca_count
    CLRF    noturno_pisca_flag

    ; Estado anterior dos botoes = 1 (solto = pull-up)
    MOVLW   0x01
    MOVWF   estado_ant_ra1
    MOVWF   estado_ant_ra2

    ; Tempo vermelho inicial = 6s
    MOVLW   TEMPO_VERMELHO
    MOVWF   tempo_vermelho_atual

    ; Configurar Timer1
    CALL    config_timer1

    ; Habilitar interrupcao do Timer1 (PIE1 fica no Banco 1)
    BSF     STATUS, RP0         ; Banco 1
    BSF     PIE1, TMR1IE        ; Habilita interrupcao Timer1
    BCF     STATUS, RP0         ; Banco 0
    BSF     INTCON, PEIE        ; Habilita interrupcoes de perifericos
    BSF     INTCON, GIE         ; Habilita interrupcao global

    ; Iniciar na fase verde
    CALL    iniciar_fase_verde

; ============================================================
; LOOP PRINCIPAL
; ============================================================
loop_principal
    ; Verificar se modo noturno esta ativo
    BTFSC   flag_modo_noturno, 0
    GOTO    loop_noturno

    ; Aguardar tick de 1 segundo (sinalizado pelo ISR)
    BTFSS   tick_flag, 0
    GOTO    loop_principal      ; Ainda nao houve tick, continua esperando

    BCF     tick_flag, 0        ; Limpa flag de tick

    ; Ler botoes com debounce por software
    CALL    ler_botoes

    ; Verificar botao RA2 (Reset) - tem prioridade maxima
    BTFSC   botao_ra2_pressionado, 0
    GOTO    executar_reset

    ; Decrementar contador da fase atual
    DECF    contador_seg, F

    ; Verificar se o botao RA1 foi pressionado durante verde ou amarelo
    BTFSC   botao_ra1_pressionado, 0
    CALL    registrar_pedestre

    ; Atualizar display de contagem binaria em RB3:RB7
    CALL    atualizar_contagem

    ; Verificar se o tempo da fase acabou
    MOVF    contador_seg, W
    BTFSC   STATUS, Z
    CALL    proxima_fase

    GOTO    loop_principal

; ============================================================
; LOOP DO MODO NOTURNO
; ============================================================
loop_noturno
    ; O ISR cuida de piscar RB1 a cada 500ms automaticamente
    ; Botoes lidos diretamente sem debounce
    ; pra garantir resposta imediata

    ; Verifica RA1 para sair do modo noturno (nivel 0 = pressionado)
    BTFSS   PORTA, 1
    GOTO    sair_modo_noturno

    ; Verifica RA2 para reset (nivel 0 = pressionado)
    BTFSS   PORTA, 2
    GOTO    executar_reset

    GOTO    loop_noturno

; ============================================================
; SUB-ROTINA: CONFIGURAR TIMER1
; Periodo = 500ms
; Timer1, prescaler 1:8, Fosc=4MHz
; 500ms = 500.000 ciclos / 8 = 62.500
; Recarga = 65536 - 62500 = 3036 = 0x0BDC
; ============================================================
config_timer1
    BCF     T1CON, TMR1ON       ; Para o Timer1
    MOVLW   TMR1H_RELOAD
    MOVWF   TMR1H
    MOVLW   TMR1L_RELOAD
    MOVWF   TMR1L
    MOVLW   b'00110001'         ; prescaler 1:8 (bit5-4=11), Timer1 ON (bit0=1)
    MOVWF   T1CON
    RETURN

; ============================================================
; SUB-ROTINA: RECARREGAR TIMER1
; ============================================================
recarregar_timer1
    BCF     T1CON, TMR1ON
    MOVLW   TMR1H_RELOAD
    MOVWF   TMR1H
    MOVLW   TMR1L_RELOAD
    MOVWF   TMR1L
    BSF     T1CON, TMR1ON
    RETURN

; ============================================================
; ROTINA DE INTERRUPCAO (ISR)
; Chamada a cada overflow do Timer1 (500ms)
; Modo normal: conta 2 ticks e sinaliza 1 segundo (tick_flag)
; Modo noturno: alterna RB1 a cada chamada (pisca 500ms)
; ============================================================
isr
    ; Salvar contexto
    MOVWF   temp_w
    SWAPF   STATUS, W
    MOVWF   temp_status

    ; Verificar se e interrupcao do Timer1 (PIR1 no Banco 0)
    BTFSS   PIR1, TMR1IF
    GOTO    fim_isr_restore2

    BCF     PIR1, TMR1IF        ; Limpa flag do Timer1

    ; Recarregar Timer1 para proximo overflow
    CALL    recarregar_timer1

    ; Verificar modo noturno para piscar LED amarelo
    BTFSC   flag_modo_noturno, 0
    GOTO    isr_noturno

    ; Modo normal: contar 2 ticks de 500ms = 1 segundo
    INCF    noturno_pisca_count, F
    MOVF    noturno_pisca_count, W
    XORLW   0x02                ; Chegou a 2 ticks?
    BTFSS   STATUS, Z
    GOTO    fim_isr

    CLRF    noturno_pisca_count
    BSF     tick_flag, 0        ; Sinaliza 1 segundo completo para o loop principal
    GOTO    fim_isr

isr_noturno
    ; Alternar RB1 a cada 500ms
    BTFSS   noturno_pisca_flag, 0
    GOTO    noturno_liga
    ; Apaga RB1
    BCF     PORTB, 1
    BCF     noturno_pisca_flag, 0
    GOTO    noturno_tick

noturno_liga
    ; Liga RB1
    BSF     PORTB, 1
    BSF     noturno_pisca_flag, 0

noturno_tick
    ; Sinaliza tick para o loop_noturno verificar os botoes
    BSF     tick_flag, 0

fim_isr
    GOTO    fim_isr_restore2

fim_isr_restore2
    ; Restaurar contexto
    SWAPF   temp_status, W
    MOVWF   STATUS
    SWAPF   temp_w, F
    SWAPF   temp_w, W
    RETFIE

; ============================================================
; SUB-ROTINA: LER BOTOES
; Detecta borda de descida (botao acabou de ser pressionado)
; Ativo em 0 (pull-up). Dispara UMA vez por pressionamento.
; Logica: botao confirmado quando estado atual = 0 E estado anterior = 1
; ============================================================
ler_botoes
    CLRF    botao_ra1_pressionado
    CLRF    botao_ra2_pressionado

    ; --- RA1: detecta borda de descida ---
    BTFSC   PORTA, 1            ; RA1 = 0? (pressionado agora)
    GOTO    ra1_solto_agora     ; Nao: vai registrar como solto

    ; RA1 esta pressionado agora (= 0)
    ; Verifica se estava solto antes (borda de descida)
    BTFSS   estado_ant_ra1, 0   ; estado anterior era 1 (solto)?
    GOTO    ra1_ja_estava_preso ; Nao: ja estava pressionado, ignora
    ; Era solto e agora pressionou: borda de descida!
    MOVLW   0x01
    MOVWF   botao_ra1_pressionado
    GOTO    salvar_ra1_zero

ra1_solto_agora
    ; RA1 solto: atualiza estado anterior como solto (1)
    MOVLW   0x01
    MOVWF   estado_ant_ra1
    GOTO    chk_ra2

ra1_ja_estava_preso
salvar_ra1_zero
    ; RA1 pressionado: atualiza estado anterior como pressionado (0)
    CLRF    estado_ant_ra1

chk_ra2
    ; --- RA2: detecta borda de descida ---
    BTFSC   PORTA, 2            ; RA2 = 0? (pressionado agora)
    GOTO    ra2_solto_agora     ; Nao: vai registrar como solto

    ; RA2 esta pressionado agora (= 0)
    BTFSS   estado_ant_ra2, 0   ; estado anterior era 1 (solto)?
    GOTO    ra2_ja_estava_preso ; Nao: ja estava pressionado, ignora
    ; Era solto e agora pressionou: borda de descida
    MOVLW   0x01
    MOVWF   botao_ra2_pressionado
    GOTO    salvar_ra2_zero

ra2_solto_agora
    MOVLW   0x01
    MOVWF   estado_ant_ra2
    RETURN

ra2_ja_estava_preso
salvar_ra2_zero
    CLRF    estado_ant_ra2
    RETURN

; ============================================================
; SUB-ROTINA: INICIAR FASE VERDE
; Acende RB0, define contador = 9s, limpa flag de extensao
; ============================================================
iniciar_fase_verde
    CLRF    PORTB               ; Apaga todos os LEDs
    BSF     PORTB, 0            ; Acende LED verde (RB0)
    MOVLW   TEMPO_VERDE
    MOVWF   contador_seg        ; Contador = 9s
    MOVLW   FASE_VERDE
    MOVWF   fase_atual
    CLRF    flag_extensao       ; Limpa flag de extensao ao iniciar verde
    CALL    atualizar_contagem
    RETURN

; ============================================================
; SUB-ROTINA: INICIAR FASE AMARELO
; Acende RB1, define contador = 3s
; ============================================================
iniciar_fase_amarelo
    CLRF    PORTB               ; Apaga todos os LEDs
    BSF     PORTB, 1            ; Acende LED amarelo (RB1)
    MOVLW   TEMPO_AMARELO
    MOVWF   contador_seg        ; Contador = 3s
    MOVLW   FASE_AMARELO
    MOVWF   fase_atual
    CALL    atualizar_contagem
    RETURN

; ============================================================
; SUB-ROTINA: INICIAR FASE VERMELHO
; Acende RB2, define contador = tempo_vermelho_atual (6 ou 9s)
; ============================================================
iniciar_fase_vermelho
    CLRF    PORTB               ; Apaga todos os LEDs
    BSF     PORTB, 2            ; Acende LED vermelho (RB2)
    MOVF    tempo_vermelho_atual, W
    MOVWF   contador_seg        ; Contador = 6s ou 9s
    MOVLW   FASE_VERMELHO
    MOVWF   fase_atual
    CALL    atualizar_contagem
    RETURN

; ============================================================
; SUB-ROTINA: PROXIMA FASE
; Gerencia a transicao entre fases
; Verde -> Amarelo -> Vermelho -> Verde
; ============================================================
proxima_fase
    ; Verifica se esta no verde
    MOVF    fase_atual, W
    XORLW   FASE_VERDE
    BTFSC   STATUS, Z
    GOTO    transicao_verde_amarelo

    ; Verifica se esta no amarelo
    MOVF    fase_atual, W
    XORLW   FASE_AMARELO
    BTFSC   STATUS, Z
    GOTO    transicao_amarelo_vermelho

    ; Estava no vermelho -> vai para verde
    GOTO    transicao_vermelho_verde

transicao_verde_amarelo
    CALL    iniciar_fase_amarelo
    RETURN

transicao_amarelo_vermelho
    ; Define tempo do vermelho: 9s se extensao pendente, 6s caso contrario
    MOVLW   TEMPO_VERMELHO
    MOVWF   tempo_vermelho_atual
    BTFSS   flag_extensao, 0    ; Bit 0 setado = extensao foi solicitada
    GOTO    sem_extensao_vermelho
    MOVLW   TEMPO_VERM_EXT      ; Extensao: vermelho passa de 6 para 9s
    MOVWF   tempo_vermelho_atual

sem_extensao_vermelho
    CALL    iniciar_fase_vermelho
    RETURN

transicao_vermelho_verde
    ; Verifica se houve pedestre neste ciclo (Bit 1 do flag_extensao)
    BTFSC   flag_extensao, 1
    GOTO    ciclo_com_pedestre

    ; Ciclo sem pedestre: incrementa contador
    INCF    ciclos_sem_pedestre, F
    MOVF    ciclos_sem_pedestre, W
    XORLW   CICLOS_NOTURNO      ; Chegou a 3 ciclos sem pedestre?
    BTFSC   STATUS, Z
    GOTO    ativar_modo_noturno
    GOTO    reiniciar_verde

ciclo_com_pedestre
    CLRF    ciclos_sem_pedestre ; Houve pedestre: zera contador de ciclos

reiniciar_verde
    MOVLW   TEMPO_VERMELHO
    MOVWF   tempo_vermelho_atual
    CLRF    flag_extensao
    CALL    iniciar_fase_verde
    RETURN

; ============================================================
; SUB-ROTINA: REGISTRAR PEDESTRE
; Chamada quando RA1 e pressionado durante verde ou amarelo
; Reserva extensao de +3s para o proximo vermelho
; ============================================================
registrar_pedestre
    ; Ignorar se extensao ja foi registrada neste ciclo
    BTFSC   flag_extensao, 0
    RETURN

    ; Ignorar se estamos na fase vermelha (ja definida no inicio)
    MOVF    fase_atual, W
    XORLW   FASE_VERMELHO
    BTFSC   STATUS, Z
    RETURN

    ; Registrar extensao pendente
    BSF     flag_extensao, 0    ; Bit 0 = extensao solicitada
    BSF     flag_extensao, 1    ; Bit 1 = houve pedestre neste ciclo
    RETURN

; ============================================================
; SUB-ROTINA: ATUALIZAR CONTAGEM BINARIA (RB3:RB7)
; Exibe o valor de contador_seg em binario nos pinos RB3 a RB7
; O valor e deslocado 3 bits a esquerda para alinhar em RB3
; ============================================================
atualizar_contagem
    ; Preserva LEDs de fase (RB0:RB2) e limpa bits de contagem (RB3:RB7)
    MOVF    PORTB, W
    ANDLW   MASK_LEDS_FASE
    MOVWF   PORTB

    ; Desloca contador_seg 3 bits a esquerda -> alinha em RB3:RB7
    MOVF    contador_seg, W
    MOVWF   temp_w
    BCF     STATUS, C
    RLF     temp_w, F           ; Shift left 1
    BCF     STATUS, C
    RLF     temp_w, F           ; Shift left 2
    BCF     STATUS, C
    RLF     temp_w, F           ; Shift left 3

    ; Combina com os LEDs de fase ja salvos em PORTB
    MOVF    PORTB, W
    IORWF   temp_w, W
    MOVWF   PORTB
    RETURN

; ============================================================
; SUB-ROTINA: EXECUTAR RESET (RA2)
; Reinicia o sistema imediatamente a partir da fase verde
; Descarta extensoes pendentes e zera todos os contadores
; ============================================================
executar_reset
    CLRF    flag_extensao
    CLRF    flag_modo_noturno
    CLRF    ciclos_sem_pedestre
    MOVLW   TEMPO_VERMELHO
    MOVWF   tempo_vermelho_atual
    CLRF    botao_ra1_pressionado
    CLRF    botao_ra2_pressionado
    CLRF    noturno_pisca_count
    CLRF    noturno_pisca_flag
    CALL    iniciar_fase_verde
    GOTO    loop_principal

; ============================================================
; SUB-ROTINA: ATIVAR MODO NOTURNO
; Ativado apos 3 ciclos completos sem pedestre
; Apenas RB1 pisca a 500ms; demais LEDs ficam apagados
; ============================================================
ativar_modo_noturno
    CLRF    PORTB               ; Apaga todos os LEDs
    BSF     flag_modo_noturno, 0
    CLRF    noturno_pisca_count
    CLRF    noturno_pisca_flag
    CLRF    tick_flag
    GOTO    loop_noturno

; ============================================================
; SUB-ROTINA: SAIR DO MODO NOTURNO
; Acionada quando RA1 e pressionado no modo noturno
; Retorna ao ciclo normal a partir da fase verde
; Zera o contador de ciclos sem pedestre
; ============================================================
sair_modo_noturno
    CLRF    PORTB               ; Apaga todos os LEDs
    CLRF    flag_modo_noturno
    CLRF    ciclos_sem_pedestre ; Zera contagem de ciclos sem pedestre
    CLRF    flag_extensao
    MOVLW   TEMPO_VERMELHO
    MOVWF   tempo_vermelho_atual
    CLRF    noturno_pisca_count
    CLRF    noturno_pisca_flag
    CLRF    tick_flag
    CALL    iniciar_fase_verde
    GOTO    loop_principal

; ============================================================
; FIM DO PROGRAMA
; ============================================================
    END