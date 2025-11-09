; Matrix Digital Rain - Assembly version (multi-drop)
; Assemble with: acme -f cbm -o matrix.prg matrix.asm

!cpu 6502

* = $c000

; Constants
SCREEN        = $0400
COLOR         = $d800
NUM_DROPS     = 40
MAX_COLS      = 40
GLYPH_BASE    = $80         ; lowest code to scan for extras
HANDPICK_COUNT = $30        ; 48 hand-picked glyphs
TOTAL_GLYPHS   = $30        ; table length (48 entries)
EARLY_CHANCE   = $05        ; n value: 1 in 5 (~20%)
EARLY_RANGE    = $07        ; rows to consider (bottom 7)
KANJI_BYTES   = 1024
KANJI_PAGES   = KANJI_BYTES / 256
KANJI_CLEAR   = 8 - KANJI_PAGES
CHARSET       = $2000       ; RAM location for charset

BRIGHT_COUNT = $08
OFFSET_TMP   = $09
TEMP_CHAR    = $0A
ROW_TMP      = $0B
BRIGHT_CHAR  = $0C
MUTATE_TIMER = $0D
MUTATE_LEN   = $0E
MUTATE_OFFSET= $0F
COPY_SRC_LO  = $11
COPY_SRC_HI  = $12
COPY_DST_LO  = $13
COPY_DST_HI  = $14
EXTRA_CAND   = $15
EXTRA_COUNT  = $16
EXTRA_ROW    = $17
ORIG_BORDER  = $18
ORIG_BACKGROUND = $19
ORIG_TEXTCOLOR  = $1A
ORIG_D018   = $1B
ORIG_DD00   = $1C
ORIG_D011   = $1D
ORIG_D016   = $1E

; Variables in zero page
col          = $fb     ; Working column (0-39)
start_row    = $fc     ; Working starting row
current_y    = $fd     ; Working current row
rand_seed    = $f6     ; PRNG state
drop_idx     = $f7     ; Loop index / helper

start:
    cld
    lda $d020
    sta ORIG_BORDER
    lda $d021
    sta ORIG_BACKGROUND
    lda $0286
    sta ORIG_TEXTCOLOR
    lda $d018
    sta ORIG_D018
    lda $dd00
    sta ORIG_DD00
    lda $d011
    sta ORIG_D011
    lda $d016
    sta ORIG_D016
    ; Clear screen
    lda #$93
    jsr $ffd2
    
    ; Set border/background to black
    lda #$00
    sta $d020
    sta $d021

    ; Force normal monochrome text mode
    lda #$1b
    sta $d011
    lda #$08
    sta $d016

    ; Set VIC bank 0 first
    lda $dd00
    and #%11111100
    ora #%00000011          ; Select VIC bank 0 ($0000-$3FFF)
    sta $dd00
    
    ; Copy bundled kanji charset to RAM at $2000
    jsr copy_charset_to_ram
    jsr build_glyph_table
    
    ; Point VIC to screen=$0400, charset=$2000 (within bank 0)
    lda #$18               ; screen block 1 @ $0400, charset block 4 @ $2000
    sta $d018

    ; Seed random generator
    lda $dc04
    eor $dc05
    eor $d012
    sta rand_seed
    bne seed_ok
    lda #$7f
    sta rand_seed
seed_ok:

    ; Clear drop slots
    ldx #NUM_DROPS-1
clear_drops:
    lda #$00
    sta drop_cols,x
    sta drop_starts,x
    sta drop_curr,x
    sta drop_timer,x
    sta drop_fade,x
    sta drop_bright,x
    sta drop_lastglyph,x
    lda #$19
    sta drop_stop,x
    lda #$04
    sta drop_state,x
    dex
    bpl clear_drops

    ldx #MAX_COLS-1
clear_used_cols:
    lda #$00
    sta used_cols,x
    dex
    bpl clear_used_cols

    ; Pre-fill all slots once at startup
    ldx #$00
pre_fill_loop:
    cpx #NUM_DROPS
    beq pre_fill_done
    jsr assign_random_column
    sta drop_cols,x
    sta col
    
    lda #$00
    sta start_row
    sta drop_starts,x
    sta drop_curr,x
    sta current_y
    sta drop_timer,x
    sta drop_fade,x
    jsr random
    and #$03
    clc
    adc #$02
    sta drop_bright,x
    jsr seed_initial_delay
    jsr assign_kill
    inx
    jmp pre_fill_loop
pre_fill_done:

    lda #$00
    sta MUTATE_TIMER

animate_loop:
    lda #$00
    sta drop_idx

frame_loop:
    jsr check_keypress
    lda drop_idx
    cmp #NUM_DROPS
    bcc process_drop
    ldx #$10
mutate_batch_loop:
    txa
    pha
    jsr mutate_char
    pla
    tax
    dex
    bne mutate_batch_loop
    jmp frame_delay

process_drop:
    tax
    lda drop_state,x
    beq drop_active
    cmp #$01
    beq drop_wait
    cmp #$03
    bne check_state5
    jmp drop_fade_black
check_state5:
    cmp #$05
    beq handle_start_delay
    jmp next_drop
handle_start_delay:
    jmp drop_start_delay

drop_active:
    lda drop_curr,x
    cmp drop_stop,x
    bcs start_wait

    lda drop_stop,x
    sec
    sbc drop_curr,x
    cmp #EARLY_RANGE
    bcc da_precheck
    bne da_draw

da_precheck:
    jsr random
da_precheck_loop:
    cmp #EARLY_CHANCE
    bcc da_precheck_done
    sec
    sbc #EARLY_CHANCE
    jmp da_precheck_loop
da_precheck_done:
    cmp #$00
    bne da_draw
    lda drop_curr,x
    sta drop_stop,x
    jmp start_wait

da_draw:
    jsr update_drop
    lda drop_curr,x
    cmp drop_stop,x
    bcs start_wait
    jmp next_drop

start_wait:
    jsr random
    and #$0f
    sta drop_timer,x
    lda #$01
    sta drop_state,x

drop_wait:
    lda drop_timer,x
    beq begin_fade
    dec drop_timer,x
    jmp next_drop

drop_start_delay:
    lda drop_timer,x
    beq start_now
    dec drop_timer,x
    jmp next_drop
start_now:
    lda #$00
    sta drop_state,x
    jmp drop_active

begin_fade:
    txa
    pha
    lda drop_cols,x
    sta col
    lda drop_starts,x
    sta current_y           ; reuse current_y as lower bound
    lda drop_curr,x
    beq grey_done           ; nothing drawn
    sec
    sbc #$01
    tay                     ; Y = last row to grey
    lda drop_curr,x
    sec
    sbc #$01
    cmp current_y
    bcc grey_done
grey_loop:
    cpy current_y
    bcc grey_done
    tya
    pha
    tax                     ; X = row
    lda col
    tay                     ; Y = column
    jsr peek_char
    cmp #$20                ; Skip blanks
    beq grey_skip_color
    lda #$0c                ; Medium grey
    jsr poke_color
grey_skip_color:
    pla
    tay
    cpy current_y
    beq grey_done
    dey
    jmp grey_loop
grey_done:
    pla
    tax                     ; restore drop index
    lda drop_starts,x
    sta drop_fade,x         ; start black fade from top of tail
    lda #$03
    sta drop_state,x
    jmp next_drop

drop_fade_black:
    lda drop_fade,x
    cmp drop_curr,x
    bcs finish_drop
df_process:
    lda drop_cols,x
    sta col
    lda drop_fade,x
    sta ROW_TMP
    lda #$04
    sta OFFSET_TMP
fade_clear_loop:
    lda ROW_TMP
    cmp drop_curr,x
    bcs fade_done
    jsr clear_fade_row
    beq fade_done_blank
    inc ROW_TMP
    dec OFFSET_TMP
    bne fade_clear_loop
    jmp fade_done
fade_done_blank:
    lda drop_curr,x
    sta ROW_TMP
fade_done:
    lda ROW_TMP
    sta drop_fade,x
    jmp next_drop

clear_fade_row:
    txa
    pha
    lda ROW_TMP
    tax
    lda col
    tay
    jsr peek_char
    cmp #$20
    beq clear_blank
    lda #$20                ; Space character
    jsr poke_char
    lda col
    tay
    lda #$00                ; Black
    jsr poke_color
    lda #$01
    bne clear_done
clear_blank:
    lda #$00
clear_done:
    sta TEMP_CHAR
    pla
    tax
    lda TEMP_CHAR
    rts

finish_drop:
    jsr release_column
    lda #$04
    sta drop_state,x
    lda #$00
    sta drop_fade,x
    sta drop_curr,x
    sta drop_starts,x
    sta drop_cols,x
    sta drop_bright,x
    sta drop_lastglyph,x
    lda #$19
    sta drop_stop,x
    jsr spawn_drop
    jsr random
    and #$1f                ; 0-31 frames
    adc #$02                ; ensure at least 2 frames
    sta drop_timer,x
    lda #$05
    sta drop_state,x
    jmp next_drop

next_drop:
    inc drop_idx
    jmp frame_loop

frame_delay:
    ldx #$10
delay_outer:
    ldy #$ff
delay_inner:
    dey
    bne delay_inner
    dex
    bne delay_outer
    jmp animate_loop

; ===== Subroutines =====

check_keypress:
    pha
    txa
    pha
    tya
    pha
    jsr $ffe4               ; GETIN - 0 if no key
    beq ck_done
    jsr restore_vic_state
    lda #$93
    jsr $ffd2
    jsr restore_colors
    jsr print_exit_message
    jmp $a474               ; BASIC warm start
ck_done:
    pla
    tay
    pla
    tax
    pla
    rts

mutate_char:
    lda MUTATE_TIMER
    beq mutate_ready
    dec MUTATE_TIMER
    rts
mutate_ready:
    lda #$01
    sta MUTATE_TIMER

    jsr random
    and #$3f
    cmp #NUM_DROPS
    bcs mutate_exit
    tax
    lda drop_state,x
    beq mutate_candidate
    cmp #$01
    bne mutate_exit
mutate_candidate:
    lda drop_curr,x
    sta current_y
    lda drop_starts,x
    sta start_row
    lda drop_curr,x
    sec
    sbc start_row
    cmp #$02
    bcc mutate_exit
    sta MUTATE_LEN
    dec MUTATE_LEN

mutate_pick_offset:
    jsr random
    and #$3f
    cmp MUTATE_LEN
    bcs mutate_pick_offset
    sta MUTATE_OFFSET

    lda drop_curr,x
    sec
    sbc #$01
    sbc MUTATE_OFFSET
    sta current_y
    lda current_y
    cmp start_row
    bcc mutate_exit

    pha                     ; save row
    lda drop_cols,x
    sta col
    jsr random_glyph
    sta TEMP_CHAR
    pla
    tax                     ; row
    lda col
    tay                     ; column
    lda TEMP_CHAR
    jsr poke_char
    jsr random
    and #$01
    beq mutate_green
    lda #$01                ; white flash
    bne mutate_color
mutate_green:
    lda #$0d                ; light green
mutate_color:
    jsr poke_color

mutate_exit:
    rts

update_drop:
    txa
    pha
    lda drop_cols,x
    sta col
    lda drop_starts,x
    sta start_row
    lda drop_curr,x
    sta current_y

    jsr draw_raindrop

    pla
    tax
    inc current_y
    lda current_y
    sta drop_curr,x
    rts

spawn_drop:
    ldx #$00
find_free_slot:
    cpx #NUM_DROPS
    beq spawn_fail
    lda drop_state,x
    cmp #$04
    beq have_slot
    inx
    bne find_free_slot

have_slot:
    jsr assign_random_column
    sta drop_cols,x
    sta col
    lda #$00
    sta drop_starts,x
    sta drop_curr,x
    sta drop_timer,x
    sta drop_fade,x
    sta drop_state,x
    sta drop_lastglyph,x
    lda #$19
    sta drop_stop,x
    jsr random
    and #$03
    clc
    adc #$02
    sta drop_bright,x
    lda #$01
    rts

spawn_fail:
    lda #$00
    rts

assign_random_column:
assign_col_loop:
    jsr random
    and #$3f
    cmp #MAX_COLS
    bcs assign_col_loop
    tay
    lda used_cols,y
    bne assign_col_loop
    lda #$01
    sta used_cols,y
    tya
    rts

release_column:
    pha
    tya
    pha
    lda drop_cols,x
    cmp #MAX_COLS
    bcs release_done
    tay
    lda #$00
    sta used_cols,y
release_done:
    pla
    tay
    pla
    rts

assign_kill:
    lda #$19
    sta drop_stop,x
    rts

seed_initial_delay:
    jsr random
    and #$7f                ; up to ~2.5 seconds at 50Hz
    sta drop_timer,x
    lda #$05
    sta drop_state,x
    rts

draw_raindrop:
    stx drop_idx
    ldy #$04
pick_head_glyph:
    jsr random_glyph
    ldx drop_idx
    cmp drop_lastglyph,x
    bne head_glyph_accept
    dey
    bne pick_head_glyph
head_glyph_accept:
    sta drop_lastglyph,x
    sta TEMP_CHAR
    ldx current_y
    ldy col
    lda TEMP_CHAR
    jsr poke_char
    
    ldx current_y
    ldy col
    lda #$01        ; White
    jsr poke_color
    
    ldx drop_idx
    
    ; Draw position above (light green) if not at start
    lda current_y
    cmp start_row
    beq no_above
    
    jsr random_glyph
    sta TEMP_CHAR
    ldx current_y
    dex              ; One row above
    ldy col
    lda TEMP_CHAR
    jsr poke_char
    
    ldx current_y
    dex
    ldy col
    lda #$0d        ; Light green
    jsr poke_color
    
    ldx drop_idx
    
no_above:
    ; Apply bright trail based on per-stream length
    lda current_y
    sta ROW_TMP            ; head row
    lda drop_bright,x
    sta BRIGHT_COUNT
    beq no_tail_branch

    lda ROW_TMP
    sec
    sbc start_row
    beq no_tail_branch        ; no tail below head
    cmp BRIGHT_COUNT
    bcs bright_len_ok
    sta BRIGHT_COUNT
bright_len_ok:
    lda BRIGHT_COUNT
    beq no_tail_branch
    lda #$01
    sta TEMP_CHAR         ; offset from head
    jmp bright_loop

no_tail_branch:
    jmp tail_done

bright_loop:
    lda TEMP_CHAR
    cmp BRIGHT_COUNT
    bcc process_bright
    beq process_bright
    jmp bright_done

process_bright:
    lda current_y
    sec
    sbc TEMP_CHAR
    sta OFFSET_TMP        ; row to highlight
    lda OFFSET_TMP
    cmp start_row
    beq bright_done
    bcc bright_done

    lda TEMP_CHAR
    cmp #$01
    bne skip_head_char
    ldx drop_idx
    ldy #$04
pick_tail_glyph:
    jsr random_glyph
    cmp drop_lastglyph,x
    bne tail_glyph_ok
    dey
    bne pick_tail_glyph
tail_glyph_ok:
    sta BRIGHT_CHAR
    txa
    pha
    lda OFFSET_TMP
    tax
    lda BRIGHT_CHAR
    ldy col
    jsr poke_char
    pla
    tax
skip_head_char:
    txa
    pha
    lda OFFSET_TMP
    tax
    lda col
    tay
    jsr peek_color
    cmp #$01
    beq bright_skip_color
    cmp #$0d
    beq bright_skip_color
    lda #$0d        ; Light green
    jsr poke_color
bright_skip_color:
    pla
    tax

    inc TEMP_CHAR
    jmp bright_loop

bright_done:
    lda current_y
    sec
    sbc TEMP_CHAR         ; first dark row below bright tail
    sta OFFSET_TMP

dark_loop:
    lda OFFSET_TMP
    cmp start_row
    bcc tail_done
    txa
    pha
    lda OFFSET_TMP
    tax
    lda col
    tay
    jsr peek_color
    cmp #$01
    beq dark_skip_color
    cmp #$0d
    beq dark_skip_color
    lda #$05        ; Dark green
    jsr poke_color
dark_skip_color:
    pla
    tax
    lda OFFSET_TMP
    beq tail_done
    dec OFFSET_TMP
    jmp dark_loop

tail_done:
    rts

; Drop state arrays
drop_cols:
    !fill NUM_DROPS,0

drop_starts:
    !fill NUM_DROPS,0

drop_curr:
    !fill NUM_DROPS,0

drop_state:
    !fill NUM_DROPS,0

drop_timer:
    !fill NUM_DROPS,0

drop_fade:
    !fill NUM_DROPS,0

drop_bright:
    !fill NUM_DROPS,0

drop_stop:
    !fill NUM_DROPS,0

used_cols:
    !fill MAX_COLS,0

drop_lastglyph:
    !fill NUM_DROPS,0

glyph_table:
    !fill TOTAL_GLYPHS,0

glyph_handpicked:
    !byte $01,$0b,$0c,$1c,$21,$23,$24,$25
    !byte $26,$2a,$2b,$2d,$30,$31,$32,$33
    !byte $34,$35,$36,$37,$38,$39,$3d,$3f
    !byte $40,$41,$42,$43,$50,$51,$53,$54
    !byte $56,$57,$61,$62,$70,$71,$73,$75
    !byte $76,$77,$78,$7b,$7c,$7d,$7e,$7f

; Copy kanji charset binary into RAM at CHARSET
copy_charset_to_ram:
    lda #<kanji_charset
    sta COPY_SRC_LO
    lda #>kanji_charset
    sta COPY_SRC_HI
    lda #<CHARSET
    sta COPY_DST_LO
    lda #>CHARSET
    sta COPY_DST_HI

    ldx #KANJI_PAGES
copy_charset_page:
    ldy #$00
copy_charset_byte:
    lda (COPY_SRC_LO),y
    sta TEMP_CHAR
    lda #$08
    sta BRIGHT_COUNT
    lda #$00
    clc
mirror_byte_loop:
    lsr TEMP_CHAR
    rol
    dec BRIGHT_COUNT
    bne mirror_byte_loop
    sta (COPY_DST_LO),y
    iny
    bne copy_charset_byte
    inc COPY_SRC_HI
    inc COPY_DST_HI
    dex
    bne copy_charset_page

    ; Clear remaining pages (unused portion of 2KB charset slot)
    lda #<(CHARSET + KANJI_BYTES)
    sta COPY_DST_LO
    lda #>(CHARSET + KANJI_BYTES)
    sta COPY_DST_HI
    ldx #KANJI_CLEAR
    beq copy_charset_done
clear_charset_page:
    ldy #$00
clear_charset_byte:
    lda #$00
    sta (COPY_DST_LO),y
    iny
    bne clear_charset_byte
    inc COPY_DST_HI
    dex
    bne clear_charset_page
copy_charset_done:
    rts

build_glyph_table:
    ldx #$00
copy_handpicked:
    cpx #HANDPICK_COUNT
    beq build_done
    lda glyph_handpicked,x
    sta glyph_table,x
    inx
    bne copy_handpicked
build_done:
    rts

; Peek character from screen RAM
; Input: X=row, Y=column
; Output: A=character (X/Y preserved)
peek_char:
    sty $03

    lda row40_lo,x
    clc
    adc $03
    sta $06
    lda row40_hi,x
    adc #$00
    sta $07

    lda $06
    clc
    adc #<SCREEN
    sta $06
    lda $07
    adc #>SCREEN
    sta $07

    ldy #$00
    lda ($06),y
    ldy $03
    rts

; Poke character to screen
; Input: A = character, X = row (0-24), Y = column (0-39)
; Screen address = 1024 + (row * 40) + column
poke_char:
    sta $02         ; Save character
    sty $03         ; Save column

    lda row40_lo,x
    clc
    adc $03
    sta $06         ; Offset low byte

    lda row40_hi,x
    adc #$00
    sta $07         ; Offset high byte

    lda $06
    clc
    adc #<SCREEN
    sta $06
    lda $07
    adc #>SCREEN
    sta $07

    lda $02
    ldy #$00
    sta ($06),y
    rts

; Poke color to color RAM
; Input: A = color, X = row, Y = column
; Color address = 55296 + (row * 40) + column
poke_color:
    sta $02         ; Save color
    sty $03         ; Save column

    lda row40_lo,x
    clc
    adc $03
    sta $06

    lda row40_hi,x
    adc #$00
    sta $07

    lda $06
    clc
    adc #<COLOR
    sta $06
    lda $07
    adc #>COLOR
    sta $07

    lda $02
    ldy #$00
    sta ($06),y
    rts

; Peek color from color RAM
; Input: X=row, Y=column
; Output: A=color (X/Y preserved)
peek_color:
    sty $03

    lda row40_lo,x
    clc
    adc $03
    sta $06
    lda row40_hi,x
    adc #$00
    sta $07

    lda $06
    clc
    adc #<COLOR
    sta $06
    lda $07
    adc #>COLOR
    sta $07

    ldy #$00
    lda ($06),y
    ldy $03
    rts

restore_vic_state:
    lda ORIG_DD00
    sta $dd00
    lda ORIG_D018
    sta $d018
    lda ORIG_D011
    sta $d011
    lda ORIG_D016
    sta $d016
    rts

restore_colors:
    lda ORIG_BORDER
    sta $d020
    lda ORIG_BACKGROUND
    sta $d021
    lda ORIG_TEXTCOLOR
    sta $0286
    rts

print_exit_message:
    lda #<exit_message
    sta COPY_SRC_LO
    lda #>exit_message
    sta COPY_SRC_HI
pem_loop:
    ldy #$00
    lda (COPY_SRC_LO),y
    beq pem_done
    jsr $ffd2
    inc COPY_SRC_LO
    bne pem_loop
    inc COPY_SRC_HI
    bne pem_loop
pem_done:
    rts

row40_lo:
    !byte $00,$28,$50,$78,$A0,$C8,$F0,$18,$40,$68,$90,$B8,$E0,$08,$30,$58,$80,$A8,$D0,$F8,$20,$48,$70,$98,$C0

row40_hi:
    !byte $00,$00,$00,$00,$00,$00,$00,$01,$01,$01,$01,$01,$01,$02,$02,$02,$02,$02,$02,$02,$03,$03,$03,$03,$03

; Pseudo-random generator (8-bit LFSR)
random:
    lda rand_seed
    asl
    bcc rand_store
    eor #$1d
rand_store:
    sta rand_seed
    rts

random_glyph:
    jsr random
    and #$2f
    tay
    lda glyph_table,y
    rts

exit_message:
    !text "THANKS FOR THE LOOK! PEACE AND LOVE!",$0d,$00

kanji_charset:
    !binary "charset_kanji.bin"

