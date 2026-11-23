[org 0x100]
jmp start

; macro: x, y, w, h, colour
%macro RECT 5
    mov ax, %1
    mov bx, %2
    mov cx, %3
    mov dx, %4
    mov si, %5
    call fillrect
%endmacro

; macro: a small plus shaped sparkle (x, y, colour)
%macro SPARK 3
    RECT %1,   %2-2, 1, 5, %3        ; vertical line
    RECT %1-2, %2,   5, 1, %3        ; horizontal line
%endmacro

; macro: one call of the printcloud function (x, y, size, colour), parameters on the stack
%macro CLOUD 4
    mov ax, %1
    push ax
    mov ax, %2
    push ax
    mov ax, %3
    push ax
    mov ax, %4
    push ax
    call printcloud
%endmacro

;=================== MAIN: only a sequence of function calls ===================
start:
    call initvideo                   ; graphics mode 13h
    call setpal                      ; sunset colours
    call setdinopal                  ; dino, cactus, text colours
    call makeflip                    ; mirrored dino for looking back
    call loadhi                      ; high score from DINOHI.DAT (DOS file services)
    call introscreen                 ; name, roll numbers, names, semester; waits for a key
    call resetstate                  ; score 0, no obstacles, slow start
    call buildgame                   ; main screen: road, clouds, dino, score
    call fadein
    call chase                       ; story: a big dino appears, the little one runs away
    call playgame                    ; the game, until a crash or ESC + Y
    call endscreen                   ; shows the score, waits for a key
    call exitgame                    ; text mode, back to DOS

; mode 13h: 320 x 200, 256 colours, ES = screen
initvideo:
    mov ax, 0x0013
    int 0x10
    mov ax, 0xA000
    mov es, ax
    cld
    ret

; intro screen: opening animation, the texts, wait for a key (int 16h), fade out
introscreen:
    call opening                     ; studio card, sky, land rising, title zoom
    mov byte [txtcol], 9             ; yellow
    mov dh, 8
    mov dl, 11
    call setcursor
    mov si, subtxt
    call printstr                    ; BIOS teletype (int 10h)
    call helpbubble                  ; "HELP ME FIND MY HOME" above the dino
    call introbox                    ; names, roll numbers, semester, keys
    mov byte [txtcol], 15
    call flushkeys                   ; forget keys pressed during the animation
    call waitkeycl                   ; wait for any key, clouds keep moving
    call fadeout
    ret

; green box at the bottom middle with the student details in the small 3x5 font
introbox:
    mov ax, 92
    mov bx, 166
    mov cx, 136
    mov dx, 34
    mov si, 18                       ; palette 18 = box green
    call fillrect
    mov word [gscale], 1
    mov word [gcol], 15              ; white
    mov si, peopletxt
    mov bx, 168
    call drawcentered
    mov si, namestxt
    mov bx, 174
    call drawcentered
    mov si, semtxt
    mov bx, 180
    call drawcentered
    mov si, infotxt
    mov bx, 186
    call drawcentered
    mov word [gcol], 9               ; yellow
    mov si, starttxt
    mov bx, 192
    call drawcentered
    ret

; the game: hook the interrupts, run frames until a crash or ESC + Y, unhook
playgame:
    ;random seed: read the BIOS tick counter from memory 0040:006C
    push ds
    mov ax, 0x0040
    mov ds, ax
    mov ax, [0x006C]
    pop ds
    mov [seed], ax
    call flushkeys
    call hook                        ; our int 8 and int 9 handlers in
pgloop:
    call gameframe
    cmp byte [quitreq], 0            ; ESC + Y
    jne pgquit
    cmp byte [gameover], 0           ; crash
    je pgloop
    call crashpause
pgquit:
    call speakeroff
    call unhook
    ret

; one frame of the game
gameframe:
    call flushkeys                   ; the BIOS buffer is not needed in the game
    cmp byte [escflag], 0            ; did the int 9 handler see ESC?
    je gfnoesc
    call escscreen
    cmp byte [quitreq], 0
    jne gfdone
gfnoesc:
    call waitframe                   ; wait for the retrace, sets the speed
    call beeptick                    ; switch the speaker off when a sound is over
    call speedramp                   ; slow start, then full speed
    call scrollroad                  ; road moves every frame with MOVSB
    call movedino                    ; jump, duck or running legs
    call spawncactus                 ; maybe start a new obstacle (random)
    call movecacti                   ; move, draw, collisions, score
    cmp byte [cactnear], 0           ; an obstacle touched the dino's area?
    je gfdone
    mov byte [blitopq], 0            ; then draw the dino again on top
    call dinoblit
gfdone:
    ret                              ; (clouds are moved by the timer interrupt)

; the run starts slowly, after 'rampcnt' frames the road speed is 4
speedramp:
    cmp word [rampcnt], 0
    je srdone
    dec word [rampcnt]
    jnz srdone
    mov word [roadspeed], 4
srdone:
    ret

; dino for this frame: a jump step, or on the ground ducking / running legs
movedino:
    cmp byte [jumping], 0            ; in the middle of a jump?
    je mdground
    call updatejump
    ret
mdground:
    mov al, [duckkey]                ; down arrow held = duck
    cmp al, [ducking]
    je mdlegs
    mov [ducking], al                ; pose changed: draw the new one at once
    mov byte [blitopq], 1
    call dinoblit
mdlegs:
    inc word [legtick]               ; legs swap every 'legrate' frames (running effect)
    mov ax, [legtick]
    cmp ax, [legrate]
    jb mddone
    mov word [legtick], 0
    xor byte [legframe], 1           ; 0 -> 1 -> 0 ...
    mov byte [blitopq], 1
    call dinoblit
mddone:
    ret

; the dino hit something: low sound and the picture stays about a second
crashpause:
    mov ax, 9000                     ; about 130 Hz
    mov cx, 15
    call beep
    mov cx, 40
crwait:
    call waitframe
    call beeptick
    loop crwait
    ret

; text mode and back to DOS
exitgame:
    call speakeroff
    mov ax, 0x0003
    int 0x10
    mov ax, 0x4C00
    int 0x21

;keyboard handler (int 9), chained to the BIOS handler like example 9.4 of the book
;space or up arrow = jump, down arrow = duck while held, ESC = exit question
;press code has bit 7 clear, release code has bit 7 set
kbisr:
    push ax
    in al, 0x60                      ; scan code of the key
    cmp al, 0x39                     ; space pressed?
    je kbjump
    cmp al, 0x48                     ; up arrow pressed?
    je kbjump
    cmp al, 0x50                     ; down arrow pressed?
    je kbduck
    cmp al, 0xD0                     ; down arrow released?
    je kbunduck
    cmp al, 0x01                     ; ESC pressed?
    jne kbend
    mov byte [cs:escflag], 1
    jmp kbend
kbduck:
    mov byte [cs:duckkey], 1
    jmp kbend
kbunduck:
    mov byte [cs:duckkey], 0
    jmp kbend
kbjump:
    cmp byte [cs:jumping], 0         ; already in the air? ignore
    jne kbend
    mov byte [cs:jumping], 1
kbend:
    pop ax
    jmp far [cs:oldint9]             ; the old handler does the rest (EOI too)

;timer handler (int 8), comes about 18 times a second (book example 9.7)
;every 'cloudrate' ticks it moves the clouds itself, so they have their own speed
timerisr:
    push ax
    mov ax, [cs:cloudtick]
    inc ax
    mov [cs:cloudtick], ax
    cmp ax, [cs:cloudrate]
    jb tmend
    mov word [cs:cloudtick], 0
    call scrollclouds                ; clouds move inside the timer interrupt
tmend:
    pop ax
    jmp far [cs:oldint8]

; saves the old int 8 / int 9 vectors and puts ours in the IVT (book: hooking an interrupt)
hook:
    cmp byte [hooked], 0
    jne hkdone
    xor ax, ax
    mov es, ax                       ; es = IVT base
    mov ax, [es:9*4]
    mov [oldint9], ax                ; old keyboard offset
    mov ax, [es:9*4+2]
    mov [oldint9+2], ax              ; old keyboard segment
    mov ax, [es:8*4]
    mov [oldint8], ax                ; old timer offset
    mov ax, [es:8*4+2]
    mov [oldint8+2], ax              ; old timer segment
    cli                              ; no interrupt while a vector is half written
    mov word [es:9*4], kbisr
    mov [es:9*4+2], cs
    mov word [es:8*4], timerisr
    mov [es:8*4+2], cs
    sti
    mov byte [hooked], 1
    mov ax, 0xA000                   ; es back to the screen
    mov es, ax
hkdone:
    ret

; puts the old int 8 and int 9 handlers back (book: unhooking interrupt)
unhook:
    cmp byte [hooked], 0
    je uhdone
    xor ax, ax
    mov es, ax
    cli
    mov ax, [oldint9]
    mov [es:9*4], ax
    mov ax, [oldint9+2]
    mov [es:9*4+2], ax
    mov ax, [oldint8]
    mov [es:8*4], ax
    mov ax, [oldint8+2]
    mov [es:8*4+2], ax
    sti
    mov byte [hooked], 0
    mov byte [duckkey], 0
    mov ax, 0xA000
    mov es, ax
uhdone:
    ret

; ================= GAME SETUP =================

; palette fades: 16 steps to black / back to the normal colours in palbuf
fadeout:
    push bx
    push cx
    mov bl, 16
fo1:
    call fadeto
    mov cx, 2
    call delayf
    dec bl
    jns fo1
    pop cx
    pop bx
    ret

fadein:
    push bx
    push cx
    mov bl, 0
fi1:
    call fadeto
    mov cx, 2
    call delayf
    inc bl
    cmp bl, 16
    jbe fi1
    pop cx
    pop bx
    ret

; everything a new run starts with
resetstate:
    xor ax, ax
    mov [score], ax
    mov [jumpstep], ax
    mov [jumpoff], ax
    mov [legtick], ax
    mov [beepleft], ax
    mov [roadpos], ax
    mov [legframe], al
    mov [gameover], al
    mov [escflag], al
    mov [jumping], al
    mov [ducking], al
    mov [facing], al
    mov [duckkey], al
    mov [cactnear], al
    mov [quitreq], al
    mov [newrec], al
    mov [cacton], al
    mov [cacton+1], al
    mov [cacton+2], al
    mov word [roadspeed], 2          ; the dino starts slowly ...
    mov word [rampcnt], 45           ; ... and runs at full speed after 45 frames
    mov word [nextgap], 400
    mov word [dinoy], 132
    ret

; the whole game screen: sky, road, clouds, dino and the score line
buildgame:
    call drawscene
    CLOUD 20,  25, 5, 8              ; x, y, size, colour: pink, medium
    CLOUD 130, 46, 3, 8              ; pink, small
    CLOUD 220, 22, 6, 9              ; yellow, big
    CLOUD 60,  78, 4, 9              ; yellow, small
    call capdinos                    ; draws the dino and keeps a fast copy of every pose
    call drawhud
    ret

; one cloud of 3 rectangles, its size scales every part (book: parameters on the stack)
; push x / push y / push size / push colour / call printcloud
; size s: top x+2s,y 6s wide | middle x,y+s 10s wide | bottom x+s,y+2s 8s wide
printcloud:
    push bp
    mov bp, sp
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    mov si, [bp+4]                   ; colour
    mov di, [bp+6]                   ; size
    mov ax, di                       ; top part
    shl ax, 1
    add ax, [bp+10]                  ; x + 2s
    mov bx, [bp+8]                   ; y
    mov cx, di
    shl cx, 1
    mov dx, cx
    shl cx, 1
    add cx, dx                       ; 6s wide
    mov dx, di                       ; s high
    call fillrect
    mov ax, [bp+10]                  ; middle part, the widest
    mov bx, [bp+8]
    add bx, di                       ; y + s
    mov cx, di
    shl cx, 1
    mov dx, cx
    shl cx, 2
    add cx, dx                       ; 10s wide
    mov dx, di
    call fillrect
    mov ax, [bp+10]                  ; bottom part
    add ax, di                       ; x + s
    mov bx, [bp+8]
    add bx, di
    add bx, di                       ; y + 2s
    mov cx, di
    shl cx, 3                        ; 8s wide
    mov dx, di
    shr dx, 1
    inc dx                           ; s/2 + 1 high
    call fillrect
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    pop bp
    ret 8

; "HI 00000 00000" at the top right
drawhud:
    mov word [gscale], 2
    mov word [gcols], 3
    mov word [grows], 5
    mov word [gcol], 7               ; grey
    mov si, font+10*15               ; H
    mov ax, 200
    mov bx, 8
    call drawglyph
    mov si, font+11*15               ; I
    mov ax, 208
    call drawglyph
    push word [hiscore]              ; parameters go on the stack (book chapter 5.5)
    mov ax, 224
    push ax
    mov ax, 7
    push ax
    call drawnum
    call drawscore
    ret

; the current score in white
drawscore:
    push ax
    push word [score]
    mov ax, 272
    push ax
    mov ax, 15
    push ax
    call drawnum
    pop ax
    ret

; turns the number on the stack into 5 digits in numbuf (divide by 10, like printnum in the book)
; push number / call todigits
todigits:
    push bp
    mov bp, sp
    push ax
    push bx
    push cx
    push dx
    push di
    mov ax, [bp+4]                   ; the number
    mov bx, 10
    mov di, numbuf+4                 ; last digit first
    mov cx, 5
tdloop:
    xor dx, dx                       ; dx:ax / 10
    div bx
    mov [di], dl                     ; remainder = next digit
    dec di
    loop tdloop
    pop di
    pop dx
    pop cx
    pop bx
    pop ax
    pop bp
    ret 2

; draws a 5 digit number at y = 8 with the 3x5 font in 2x2 squares
; push number / push x / push colour / call drawnum
drawnum:
    push bp
    mov bp, sp
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push word [bp+8]                 ; number
    call todigits
    mov ax, [bp+6]                   ; erase the old digits
    mov bx, 8
    mov cx, 40
    mov dx, 10
    call skyfill
    mov ax, [bp+4]
    mov [gcol], ax                   ; colour
    mov word [gscale], 2
    mov word [gcols], 3
    mov word [grows], 5
    mov ax, [bp+6]                   ; x
    xor di, di
dnloop:
    mov dl, [numbuf+di]
    xor dh, dh
    mov si, dx
    shl si, 4
    sub si, dx                       ; digit*15 = offset into the font
    add si, font
    call drawglyph
    add ax, 8                        ; 6 pixel digit + 2 gap
    inc di
    cmp di, 5
    jb dnloop
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    pop bp
    ret 6

; score = number of obstacles the dino got past (called when one leaves the screen)
; every 10 points: a short beep and the game gets faster (up to 8 pixels a frame)
addpoint:
    push ax
    push bx
    push cx
    push dx
    inc word [score]
    call drawscore
    mov ax, [score]
    xor dx, dx
    mov bx, 10
    div bx                           ; dx = score mod 10
    cmp dx, 0
    jne apdone
    mov ax, 1193                     ; 1000 Hz
    mov cx, 6
    call beep
    cmp word [roadspeed], 8
    jae apdone
    add word [roadspeed], 2          ; stays even (the cactus code needs that)
apdone:
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; new record? keep it and write it to the file
checkhi:
    mov ax, [score]
    cmp ax, [hiscore]
    jbe chdone
    mov [hiscore], ax
    mov byte [newrec], 1
    call savehi
chdone:
    ret

; reads the 2 byte high score from DINOHI.DAT (int 21h 3Dh, 3Fh, 3Eh), no file = 0
loadhi:
    mov ax, 0x3D00                   ; open existing file, read only
    mov dx, hifile
    int 0x21
    jc lhdone                        ; no file yet
    mov bx, ax                       ; file handle
    mov ah, 0x3F                     ; read
    mov cx, 2
    mov dx, hiscore
    int 0x21
    mov ah, 0x3E                     ; close
    int 0x21
lhdone:
    ret

; writes the high score (int 21h 3Ch create, 40h write, 3Eh close)
savehi:
    mov ah, 0x3C
    xor cx, cx                       ; normal file
    mov dx, hifile
    int 0x21
    jc shdone
    mov bx, ax
    mov ah, 0x40
    mov cx, 2
    mov dx, hiscore
    int 0x21
    mov ah, 0x3E
    int 0x21
shdone:
    ret

; ================= SOUND (PC speaker = PIT channel 2) =================

; AX = PIT divisor (1193180 / frequency), CX = how many frames it plays
beep:
    mov [beepleft], cx
; AX = divisor, plays until speakeroff
tone:
    push ax
    mov al, 0xB6                     ; channel 2, low then high byte, square wave
    out 0x43, al
    pop ax
    out 0x42, al                     ; low byte of the divisor
    mov al, ah
    out 0x42, al                     ; high byte
    in al, 0x61
    or al, 3                         ; speaker on, connected to the timer
    out 0x61, al
    ret

; called once a frame, stops the sound when its frames are over
beeptick:
    cmp word [beepleft], 0
    je btdone
    dec word [beepleft]
    jnz btdone
    call speakeroff
btdone:
    ret

speakeroff:
    push ax
    in al, 0x61
    and al, 0xFC                     ; clear the two speaker bits
    out 0x61, al
    pop ax
    ret

; ================= STORY: THE BIG DINO =================
; 1. the little dino stands still, facing right
; 2. it looks back to the left (mirrored picture)
; 3. a big long-neck dino pushes its head in from the left edge, with a low growl
; 4. the little dino's eyes go wide, a "!" pops up, the big dino roars
; 5. the little dino jumps, turns to the right in the air and lands
; 6. the big head is left behind (slides back out), then the game starts running

chase:
    mov cx, 30
    call delayf                      ; 1. standing still

    mov byte [facing], 1             ; 2. look left
    call clearbox
    call drawdino
    mov cx, 20
    call delayf

    mov word [bigx], -44             ; 3. the big head comes in, 2 pixels a frame
    mov ax, 12000                    ; low growl, about 100 Hz
    call tone
chin:
    call waitframe
    call drawbig
    add word [bigx], 2
    cmp word [bigx], 12
    jle chin
    call speakeroff

    mov byte [blitopq], 1            ; 4. scared pose (facing left, eyes wide)
    call dinoblit
    RECT 36, 110, 10, 18, 15         ; white bubble
    RECT 40, 128, 2,  3,  15         ; little tail down to the dino
    RECT 40, 113, 2,  8,  12         ; red "!"
    RECT 40, 123, 2,  2,  12
    mov ax, 8000                     ; roar, about 150 Hz
    mov cx, 25
    call beep
    mov cx, 25
chroar:
    call waitframe
    call beeptick
    loop chroar
    mov ax, 36                       ; bubble away
    mov bx, 110
    mov cx, 10
    mov dx, 21
    call skyfill

    mov byte [jumping], 1            ; 5. jump ...
    mov word [jumpstep], 0
chjump:
    call waitframe
    call beeptick
    cmp word [jumpstep], 8           ; ... top of the jump: turn to the right
    jne chnoturn
    mov byte [facing], 0
chnoturn:
    call updatejump                  ; draws the pose that matches 'facing'
    cmp byte [jumping], 0
    jne chjump
    call speakeroff

chout:                               ; 6. the big head slides back out
    call waitframe
    sub word [bigx], 6
    call drawbig
    cmp word [bigx], -44
    jg chout
    xor ax, ax
    mov bx, 50
    mov cx, 58
    mov dx, 34
    call skyfill
    ret

; draws the big dino at x = [bigx]: the neck from the left edge, then the head
; the band x 0-57, y 50-83 is pure sky, so it is simply painted over each frame
drawbig:
    xor ax, ax                       ; wipe the old picture
    mov bx, 50
    mov cx, 58
    mov dx, 34
    call skyfill
    mov cx, [bigx]                   ; neck width = head x + 2
    add cx, 2
    cmp cx, 0
    jle dbghead                      ; head still off the screen: no neck yet
    xor ax, ax
    mov bx, 62
    mov dx, 1
    mov si, 0
    call fillrect                    ; black top line of the neck
    mov bx, 77
    call fillrect                    ; black bottom line
    mov bx, 63
    mov dx, 14
    mov si, 21
    call fillrect                    ; thick dark neck
    mov bx, 72
    mov dx, 3
    mov si, 20
    call fillrect                    ; lighter belly stripe along the neck
dbghead:
    mov di, bighead
    mov ax, [bigx]
    mov bx, 52
    mov word [bmpcols], 22
    mov word [bmprows], 15
    mov byte [bmpopaque], 0
    call drawbmp                     ; drawbmp skips the part left of x = 0
    ret

; makes mirrored copies of the dino body and legs (each row read backwards)
makeflip:
    mov si, dino
    mov di, dinoflip
    mov cx, 15                       ; 15 body rows
    call fliprows
    mov si, dinorun1
    mov di, legflip
    mov cx, 5                        ; 5 leg rows
    call fliprows
    ret

; SI = source rows, DI = destination, CX = rows, every row is 21 bytes
fliprows:
frrow:
    push cx
    mov cx, 21
    add si, 20                       ; last character of the row
frcol:
    mov al, [si]
    mov [di], al
    dec si                           ; source goes right to left
    inc di                           ; destination goes left to right
    loop frcol
    add si, 22                       ; si is 1 before the row now: jump to the next row
    pop cx
    loop frrow
    ret

; big round eyes for the scared pose (the dino faces left)
wideeyes:
    RECT 43, 138, 6, 8, 0            ; black ring
    RECT 44, 139, 4, 6, 15           ; white eye
    RECT 44, 141, 2, 2, 12           ; red pupil, looking left
    ret

; ================= OPENING ANIMATION (like the reference video) =================
; 1. studio card with sparkles, 2. sky fades in, 3. ground + dino + cactus rise
; from the bottom, 4. the title zooms in

; reads the 256 palette colours from the VGA card into palbuf (full brightness copy)
readpal:
    push ax
    push cx
    push dx
    push di
    mov dx, 0x3C7                    ; DAC read index port
    xor al, al                       ; start at colour 0
    out dx, al
    mov dx, 0x3C9                    ; DAC data port
    mov di, palbuf
    mov cx, 768                      ; 256 colours * 3 values
rpl:
    in al, dx
    mov [di], al
    inc di
    loop rpl
    pop di
    pop dx
    pop cx
    pop ax
    ret

; sets the whole palette to brightness BL (0 = black ... 16 = normal)
fadeto:
    push ax
    push cx
    push dx
    push si
    mov dx, 0x3C8
    xor al, al
    out dx, al                       ; start writing at colour 0
    inc dx                           ; 0x3C9 = data port
    mov si, palbuf
    mov cx, 768
ftl:
    mov al, [si]
    mul bl                           ; value * level
    shr ax, 4                        ; / 16
    out dx, al
    inc si
    loop ftl
    pop si
    pop dx
    pop cx
    pop ax
    ret

; fills the rows 130-199 with plain sky (colour = 32 + row, the last sky colour below the horizon)
basefill:
    push ax
    push bx
    push cx
    push di
    mov di, 130*320
    mov bx, 130                      ; row number
bfrow:
    mov ax, bx
    add al, 32                       ; sky colour of this row
    cmp bx, 172
    jb bfok
    mov al, 203                      ; below the horizon: keep the last sky colour
bfok:
    mov ah, al
    mov cx, 160
    rep stosw                        ; one row of 320 pixels
    inc bx
    cmp bx, 200
    jb bfrow
    pop di
    pop cx
    pop bx
    pop ax
    ret

; moves the menu clouds (screen rows 72-95) left by 1 pixel, the left pixel comes back on the right
scrollmenu:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push ds
    mov ax, 0xA000                   ; DS = ES = screen
    mov ds, ax
    mov bx, 72*320                   ; first cloud row
    mov dx, 24                       ; rows 72 to 95
smrow:
    mov al, [bx]                     ; save the leftmost pixel
    mov si, bx
    inc si
    mov di, bx
    mov cx, 319
    rep movsb                        ; shift the row left by 1
    mov [es:di], al                  ; old leftmost pixel goes to x = 319
    add bx, 320
    dec dx
    jnz smrow
    pop ds
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; like delayf (waits CX frames) but the clouds keep moving all the time
delaycl:
    push cx
dclp:
    call waitframe
    xor byte [cltog], 1              ; clouds move every second frame
    jz dcskip
    call scrollmenu
dcskip:
    loop dclp
    pop cx
    ret

; waits for a key, the clouds keep moving while we wait
waitkeycl:
wkl:
    mov ah, 1                        ; is a key waiting?
    int 0x16
    jnz wkgot
    mov cx, 1
    call delaycl                     ; one frame, clouds move
    jmp wkl
wkgot:
    mov ah, 0                        ; take the key out of the buffer
    int 0x16
    ret

; one frame of the rising land: AX = how many rows the land is still below its place
; no second buffer: ES is moved down, so the normal drawing routines paint lower on the screen
drawrise:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    mov bp, ax
    call waitframe                   ; start right after the retrace (less flicker)
    call basefill                    ; wipe the old land (plain sky, rows 130-199)
    mov ax, bp                       ; 1 row = 320 bytes = 20 paragraphs
    mov bx, 20
    mul bx
    add ax, 0xA000
    mov es, ax                       ; everything drawn now lands bp rows lower
    call drawground
    xor ax, ax
drroad:
    call roadcol                     ; road texture, column by column
    inc ax
    cmp ax, 320
    jb drroad
    call drawdino                    ; the standing dino
    call drawcactus                  ; the cactus
    mov ax, 0xA000                   ; ES back to the real screen
    mov es, ax
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; the whole opening, the palette is black (level 0) while things are drawn
opening:
    call readpal                     ; keep the normal colours so we can fade them
    mov bl, 0
    call fadeto                      ; everything black

    ; ---- part 1: studio card on a black screen ----
    mov ax, 0
    mov bx, 0
    mov cx, 320
    mov dx, 200
    mov si, 0
    call fillrect                    ; clear the screen
    mov word [gscale], 1
    mov word [gcol], 7               ; grey
    mov si, cardtxt
    mov bx, 84
    call drawcentered                ; small grey line
    mov word [gscale], 2
    mov word [gcol], 15              ; white
    mov si, namestxt
    mov bx, 96
    call drawcentered                ; the two roll numbers, bigger
    mov bl, 0
fin1:                                ; fade in, 17 steps
    call fadeto
    mov cx, 2
    call delayf
    inc bl
    cmp bl, 16
    jbe fin1
    mov bp, 2                        ; sparkles blink 2 times (set A, then set B)
twloop:
    SPARK 90,  90,  15
    SPARK 250, 100, 15
    SPARK 160, 122, 15
    mov cx, 10
    call delayf
    SPARK 90,  90,  0                ; erase set A
    SPARK 250, 100, 0
    SPARK 160, 122, 0
    SPARK 104, 112, 15
    SPARK 214, 84,  15
    SPARK 130, 78,  15
    mov cx, 10
    call delayf
    SPARK 104, 112, 0                ; erase set B
    SPARK 214, 84,  0
    SPARK 130, 78,  0
    dec bp
    jnz twloop
    mov bl, 16
fout1:                               ; fade out
    call fadeto
    mov cx, 2
    call delayf
    dec bl
    jns fout1

    ; ---- part 2: sky and clouds, the clouds start to move ----
    call drawsky                     ; sky rows 0-171
    call basefill                    ; plain sky rows 130-199 (the land is not there yet)
    CLOUD 6,   74, 5, 8              ; pink   (the menu clouds move in rows 72-95)
    CLOUD 262, 80, 5, 9              ; yellow
    mov bl, 0
fin2:                                ; sky fades in (like the video)
    call fadeto
    mov cx, 2
    call delaycl
    inc bl
    cmp bl, 16
    jbe fin2
    mov cx, 200                      ; clouds drift for a long time (about 6 seconds)
    call delaycl

    ; ---- part 3: the land, the dino and the cactus rise from the bottom ----
    xor bp, bp                       ; bp = position in the riseoff table
rise:
    mov ax, [riseoff+bp]
    call drawrise
    mov cx, 2
    call delaycl
    add bp, 2
    cmp bp, 26                       ; 13 steps
    jb rise
    mov cx, 15
    call delaycl

    ; ---- part 4: the title zooms in (size 2 -> 6) ----
    mov word [gscale], 2
zoom:
    mov ax, 0                        ; erase the old title
    mov bx, 8
    mov cx, 320
    mov dx, 56
    call skyfill
    mov ax, 47                       ; title width = 47 * size
    mul word [gscale]
    shr ax, 1
    mov bx, 160
    sub bx, ax                       ; x = 160 - width / 2 (centred)
    push bx
    mov ax, 7                        ; title height = 7 * size
    mul word [gscale]
    shr ax, 1
    mov bx, 35
    sub bx, ax                       ; y = 35 - height / 2
    pop ax                           ; ax = x, bx = y
    mov di, titletxt
    call drawtitle
    mov cx, 4
    call delaycl
    inc word [gscale]
    cmp word [gscale], 6
    jbe zoom
    mov cx, 10
    call delaycl
    ret

; ================= MESSAGE BUBBLE (main screen) =================

; waits CX frames (about 35 frames = 1 second), CX must not be 0
delayf:
    push cx
delayloop:
    call waitframe
    loop delayloop
    pop cx
    ret

; pop-up message box that grows in 4 steps (like a speech bubble popping)
; AX = centre x, BX = centre y, CX = half width, DX = half height (final size)
popbox:
    push ax
    push bx
    push cx
    push dx
    push si
    push bp
    mov [popcx], ax                  ; remember the numbers
    mov [popcy], bx
    mov [popw], cx
    mov [poph], dx
    mov bp, 1                        ; step 1..4
pbstep:
    mov ax, [popw]
    mul bp
    shr ax, 2                        ; half width = popw * step / 4
    mov cx, ax
    mov ax, [poph]
    mul bp
    shr ax, 2                        ; half height = poph * step / 4
    mov dx, ax
    mov ax, [popcx]
    sub ax, cx                       ; x = centre - half width
    mov bx, [popcy]
    sub bx, dx                       ; y = centre - half height
    shl cx, 1                        ; width  = 2 * half width
    shl dx, 1                        ; height = 2 * half height
    mov si, 18                       ; box green
    call fillrect
    mov cx, 3                        ; short wait between the steps
    call delaycl
    inc bp
    cmp bp, 4
    jbe pbstep
    pop bp
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; message bubble on the main screen: "HELP ME FIND MY HOME" above the standing dino
helpbubble:
    push ax
    push bx
    push cx
    push dx
    push si
    mov cx, 12                       ; short wait before the message
    call delaycl
    mov ax, 160                      ; bubble centre x
    mov bx, 108                      ; bubble centre y
    mov cx, 85                       ; half width  -> 170 wide
    mov dx, 12                       ; half height -> 24 high
    call popbox                      ; grows in 4 steps
    RECT 80, 120, 12, 3, 18          ; little tail pointing at the dino
    RECT 76, 123, 8,  3, 18
    RECT 72, 126, 5,  3, 18
    mov word [gscale], 2             ; text size
    mov word [gcol], 15              ; white
    mov si, msg1
    mov bx, 103                      ; text y
    call drawcentered
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; small text: draws the 0 ended string at SI with the 3x5 font (sfglyphs)
; AX=x BX=y, colour in gcol, size in gscale, letters are always capitals
drawtext:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    mov [tx], ax
    mov [ty], bx
    mov word [gcols], 3
    mov word [grows], 5
dtloop:
    mov al, [si]
    cmp al, 0
    je dtdone
    cmp al, 'a'
    jb dtup
    cmp al, 'z'
    ja dtup
    sub al, 32                       ; small letter -> capital
dtup:
    cmp al, ' '
    je dtnext
    mov bx, sfchars
    xor cx, cx
dtfind:
    cmp byte [bx], 0                 ; not in the table: skip
    je dtnext
    cmp [bx], al
    je dtfound
    inc bx
    inc cx
    jmp dtfind
dtfound:
    mov ax, cx
    mov dl, 15                       ; 15 bytes per glyph
    mul dl
    add ax, sfglyphs
    push si
    mov si, ax
    mov ax, [tx]
    mov bx, [ty]
    call drawglyph
    pop si
dtnext:
    mov ax, [gscale]
    shl ax, 2                        ; glyph 3 squares + 1 gap
    add [tx], ax
    inc si
    jmp dtloop
dtdone:
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; same as drawtext but centred on the screen, SI=string BX=y
drawcentered:
    push ax
    push cx
    push dx
    push di
    mov di, si
    xor cx, cx
dcl:
    cmp byte [di], 0
    je dcd
    inc di
    inc cx
    jmp dcl
dcd:
    shl cx, 2                        ; 4 squares per letter
    dec cx                           ; no gap after the last one
    mov ax, [gscale]
    mul cx                           ; ax = width in pixels
    mov cx, 320
    sub cx, ax
    shr cx, 1
    mov ax, cx                       ; ax = x
    call drawtext
    pop di
    pop dx
    pop cx
    pop ax
    ret

; throws away every key waiting in the BIOS buffer
flushkeys:
    mov ah, 1
    int 0x16
    jz fkdone
    mov ah, 0
    int 0x16
    jmp flushkeys
fkdone:
    ret

; DH=row DL=column (text rows are 8 pixels high)
setcursor:
    mov ah, 2
    mov bh, 0
    int 0x10
    ret

; prints the 0 ended text at SI in white (works in graphics mode too)
printstr:
    mov al, [si]
    cmp al, 0
    je psdone
    mov ah, 0x0E
    mov bh, 0
    mov bl, [txtcol]
    int 0x10
    inc si
    jmp printstr
psdone:
    ret

; black strip over screen rows 96-111, used for the messages
drawbox:
    mov ax, 0
    mov bx, 96
    mov cx, 320
    mov dx, 16
    mov si, 0
    call fillrect
    ret

; keeps a copy of the strip so the game can continue after 'No'
savebar:
    push ds
    push es
    mov ax, 0xA000
    mov ds, ax
    push cs
    pop es
    mov si, 96*320
    mov di, savebuf
    mov cx, 2560                     ; 16 rows * 320 / 2 words
    rep movsw
    pop es
    pop ds
    ret

restorebar:
    mov si, savebuf
    mov di, 96*320
    mov cx, 2560
    rep movsw
    ret

; ESC was pressed: ask, Y = leave, anything else = continue
escscreen:
    mov byte [escflag], 0
    call speakeroff
    call savebar
    call drawbox
    mov dh, 12
    mov dl, 0
    call setcursor
    mov si, esctxt1
    call printstr
    mov dh, 13
    mov dl, 0
    call setcursor
    mov si, esctxt2
    call printstr
    call flushkeys
    mov ah, 0                        ; wait for a key (software interrupt)
    int 0x16
    cmp al, 'Y'
    je escyes
    cmp al, 'y'
    je escyes
    call restorebar
    cmp word [jumpstep], 0           ; a key pressed here must not start a jump
    jne escout
    mov byte [jumping], 0
escout:
    mov byte [escflag], 0            ; ESC used as the answer must not ask again
    ret
escyes:
    mov byte [quitreq], 1            ; playgame stops, the end screen shows the score
    ret

; end screen (after a crash or ESC + Y): big title and the score, any key = exit
endscreen:
    call checkhi                     ; a new record goes into the file
    call setpal                      ; same sunset colours as the game
    mov word [dinoy], 132
    mov byte [legframe], 0
    mov byte [ducking], 0
    call drawscene
    CLOUD 8,   84, 5, 8              ; pink
    CLOUD 262, 70, 4, 9              ; yellow
    call drawdino
    call drawcactus
    mov word [gscale], 5
    mov di, overtxt
    mov ax, 27
    mov bx, 18
    call drawtitle
    mov byte [txtcol], 9
    mov dh, 8
    mov dl, 15
    call setcursor
    mov si, yourtxt
    call printstr
    push word [score]                ; score -> 5 digits in numbuf
    call todigits
    mov word [gscale], 4
    mov word [gcol], 17              ; shadow
    mov ax, 126
    mov bx, 84
    call bigscore
    mov word [gcol], 16              ; gold
    mov ax, 122
    mov bx, 80
    call bigscore
    cmp byte [newrec], 0
    je esnonew
    mov word [gscale], 2
    mov word [gcol], 15
    mov si, newtxt
    mov bx, 108
    call drawcentered
esnonew:
    mov ax, 100                      ; small green box, bottom middle
    mov bx, 188
    mov cx, 120
    mov dx, 11
    mov si, 18
    call fillrect
    mov word [gscale], 1
    mov word [gcol], 15
    mov si, exittxt
    mov bx, 191
    call drawcentered
    call flushkeys                   ; keys pressed while crashing are thrown away
    mov ah, 0                        ; wait for any key (software interrupt)
    int 0x16
    ret

; one step of the jump, the height comes from jumptab
; the dino is drawn on top of the old picture, only the strip it left is erased
updatejump:
    cmp word [jumpstep], 0           ; first step: stand up and play the jump sound
    jne ujgo
    mov byte [ducking], 0
    mov ax, 1491                     ; 800 Hz
    mov cx, 3
    call beep
ujgo:
    cmp byte [duckkey], 0            ; down arrow in the air = fall faster
    je ujnofall
    cmp word [jumpstep], 7
    jb ujnofall
    cmp word [jumpstep], 15
    jae ujnofall
    mov word [jumpstep], 15          ; skip the floating part
ujnofall:
    mov bx, [jumpstep]
    shl bx, 1
    mov ax, [jumptab+bx]
    mov [jumpoff], ax
    mov bx, 132
    sub bx, ax                       ; bx = new top y
    mov cx, [dinoy]                  ; cx = old top y
    cmp bx, cx
    je ujsame                        ; same height: nothing to move
    jl ujup
    mov dx, bx                       ; moved down: strip at the top
    sub dx, cx
    push bx
    mov bx, cx
    jmp ujerase
ujup:
    mov dx, cx                       ; moved up: strip at the bottom
    sub dx, bx
    push bx
    add bx, 40
ujerase:
    mov ax, 30
    mov cx, 42
    call skyfill
    pop bx
    mov [dinoy], bx
ujsame:
    mov byte [blitopq], 1            ; opaque: sky is painted too, no blinking
    call dinoblit
    inc word [jumpstep]
    cmp word [jumpstep], 23          ; last entry of jumptab done?
    jb ujout
    mov byte [jumping], 0            ; landed
    mov word [jumpstep], 0
ujout:
    ret

; dino colours: palette entries 10-14, 15 white, 16 gold, 17 dark plum, 18 box green,
; 19 fire orange, 20 rock, 21 dark rock
setdinopal:
    mov dx, 0x3C8
    mov al, 10                       ; start writing at palette index 10
    out dx, al
    mov dx, 0x3C9
    mov al, 14                       ; index 10: body, forest green (14,34,16)
    out dx, al
    mov al, 34
    out dx, al
    mov al, 16
    out dx, al
    mov al, 56                       ; index 11: horns/spikes, bone (56,52,38)
    out dx, al
    mov al, 52
    out dx, al
    mov al, 38
    out dx, al
    mov al, 63                       ; index 12: eye, red (63,10,6)
    out dx, al
    mov al, 10
    out dx, al
    mov al, 6
    out dx, al
    mov al, 26                       ; index 13: belly/jaw, light green (26,46,20)
    out dx, al
    mov al, 46
    out dx, al
    mov al, 20
    out dx, al
    mov al, 6                        ; index 14: cactus, dark green (6,26,20)
    out dx, al
    mov al, 26
    out dx, al
    mov al, 20
    out dx, al
    mov al, 63                       ; index 15: white
    out dx, al
    out dx, al
    out dx, al
    mov al, 63                       ; index 16: gold (63,52,8)
    out dx, al
    mov al, 52
    out dx, al
    mov al, 8
    out dx, al
    mov al, 18                       ; index 17: dark plum for shadows (18,6,14)
    out dx, al
    mov al, 6
    out dx, al
    mov al, 14
    out dx, al
    mov al, 8                        ; index 18: text box green (8,38,14)
    out dx, al
    mov al, 38
    out dx, al
    mov al, 14
    out dx, al
    mov al, 63                       ; index 19: fire orange (63,30,4)
    out dx, al
    mov al, 30
    out dx, al
    mov al, 4
    out dx, al
    mov al, 34                       ; index 20: rock brown (34,24,18)
    out dx, al
    mov al, 24
    out dx, al
    mov al, 18
    out dx, al
    mov al, 20                       ; index 21: dark rock (20,13,10)
    out dx, al
    mov al, 13
    out dx, al
    mov al, 10
    out dx, al
    ret

; sky, ground and the road, used by every screen
drawscene:
    call drawsky
    call drawground
    xor ax, ax                       ; road texture: every column once
dsroad:
    call roadcol
    inc ax
    cmp ax, 320
    jb dsroad
    ret

; a cactus for the intro and end screens
drawcactus:
    mov di, cactus2
    mov ax, 240
    mov bx, 138
    mov word [bmpcols], 10
    mov word [bmprows], 17
    mov byte [bmpopaque], 0
    call drawbmp
    ret

; draws every pose once and copies it from the screen into its buffer
; pose 0/1 = running legs, pose 2/3 = ducking with running legs, pose 4 = scared, facing left
capdinos:
    xor bx, bx                       ; pose number
cdloop:
    mov al, bl
    and al, 1
    mov [legframe], al               ; bit 0 = leg frame
    mov al, bl
    shr al, 1
    mov [ducking], al                ; bit 1 = ducking
    call clearbox
    push bx
    call drawdino
    pop bx
    push bx
    shl bx, 1
    mov di, [dinopixtab+bx]
    call capture
    pop bx
    inc bx
    cmp bx, 4
    jb cdloop
    mov byte [legframe], 0           ; pose 4: facing left, scared (for the story)
    mov byte [ducking], 0
    mov byte [facing], 1
    call clearbox
    call drawdino
    call wideeyes
    mov di, dinopix4
    call capture
    mov byte [facing], 0             ; leave the standing dino on the screen
    call clearbox
    call drawdino
    ret

; sky over the 42 x 40 dino box
clearbox:
    push ax
    push bx
    push cx
    push dx
    mov ax, 30
    mov bx, 132
    mov cx, 42
    mov dx, 40
    call skyfill
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; DI = buffer, copies the 42 x 40 box at x 30, y 132
capture:
    push ds
    mov ax, 0xA000
    mov ds, ax
    push cs
    pop es
    mov si, 132*320+30
    mov dx, 40
caprow:
    mov cx, 21                       ; 42 bytes = 21 words
    push si
    rep movsw
    pop si
    add si, 320
    dec dx
    jnz caprow
    pop ds
    mov ax, 0xA000
    mov es, ax
    ret

; draws the saved dino at x 30, y [dinoy], only bytes below 32 belong to the dino
; blitopq = 1: the other bytes are painted with sky, 0: they are left alone
dinoblit:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    mov bx, 8                        ; facing left: pose 4 (word index 8)
    cmp byte [facing], 0
    jne dbpose
    mov bl, [ducking]                ; else pose = ducking*2 + leg frame
    shl bl, 1
    add bl, [legframe]
    xor bh, bh
    shl bx, 1
dbpose:
    mov si, [dinopixtab+bx]
    mov ax, [dinoy]
    mov bx, ax
    shl ax, 6
    shl bx, 8
    add ax, bx
    add ax, 30
    mov di, ax                       ; screen offset
    mov bh, [dinoy]
    add bh, 32                       ; bh = sky colour of the first row
    mov bl, [blitopq]
    mov bp, 40                       ; rows
dbrow:
    mov cx, 42
    push di
dbpix:
    lodsb
    cmp al, 32
    jb dbput                         ; dino pixel
    cmp bl, 0
    je dbskip                        ; transparent: leave the screen alone
    mov al, bh                       ; opaque: sky
dbput:
    mov [es:di], al
dbskip:
    inc di
    loop dbpix
    pop di
    add di, 320
    inc bh
    dec bp
    jnz dbrow
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; draws one bitmap of '#' and '.' made of squares
; SI=bitmap AX=x BX=y, gcols x grows, gscale = square size, gcol = colour
drawglyph:
    push ax
    push bx
    push cx
    push dx
    push si
    push bp
    mov [gx], ax
    mov bp, [grows]
dgrow:
    mov ax, [gx]
    mov cx, [gcols]
dgcol:
    cmp byte [si], '#'
    jne dgskip
    push cx
    push si
    mov cx, [gscale]
    mov dx, [gscale]
    mov si, [gcol]
    call fillrect
    pop si
    pop cx
dgskip:
    inc si
    add ax, [gscale]
    loop dgcol
    add bx, [gscale]
    dec bp
    jnz dgrow
    pop bp
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; draws the 0 ended text at DI in the big letters, AX=x BX=y, gscale = size
; letters come from the table 'letters', glyph number = place in that table
drawword:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    mov [wx], ax
    mov [wy], bx
    mov word [gcols], 5
    mov word [grows], 7
dwloop:
    mov dl, [di]
    cmp dl, 0
    je dwdone
    cmp dl, ' '
    je dwnext
    mov bx, letters
    xor cx, cx
dwfind:
    cmp [bx], dl
    je dwfound
    inc bx
    inc cx
    jmp dwfind
dwfound:
    mov ax, cx
    mov dl, 35                       ; 35 bytes per letter
    mul dl
    add ax, glyphs
    mov si, ax
    mov ax, [wx]
    mov bx, [wy]
    call drawglyph
dwnext:
    mov ax, [gscale]
    mov dx, 6                        ; letter + 1 square gap
    mul dx
    add [wx], ax
    inc di
    jmp dwloop
dwdone:
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; big title: dark shadow first, then the gold letters
drawtitle:
    push ax
    push bx
    mov word [gcol], 17
    add ax, 4
    add bx, 4
    call drawword
    pop bx
    pop ax
    mov word [gcol], 16
    call drawword
    ret

; the 5 digits in numbuf (fill it with todigits first) in the 3x5 font, AX=x BX=y, gscale, gcol
bigscore:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    mov word [gcols], 3
    mov word [grows], 5
    xor di, di
bsloop:
    mov dl, [numbuf+di]
    xor dh, dh
    mov si, dx
    shl si, 4
    sub si, dx                       ; digit*15
    add si, font
    call drawglyph
    mov cx, [gscale]
    shl cx, 2                        ; digit 3 squares + 1 gap
    add ax, cx
    inc di
    cmp di, 5
    jb bsloop
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

;palette
setpal:
    mov word [pal1], seg1
    mov word [pal2], seg2
    jmp setpalgo
setgreen:
    mov word [pal1], segg1
    mov word [pal2], segg2
setpalgo:
    ;cloud colours: index 8 aur 9
    mov dx, 0x3C8
    mov al, 8
    out dx, al
    mov dx, 0x3C9
    mov al, 63                       ; index 8: pink (63,30,40)
    out dx, al
    mov al, 30
    out dx, al
    mov al, 40
    out dx, al
    mov al, 63                       ; index 9: yellow (63,55,20)
    out dx, al
    mov al, 55
    out dx, al
    mov al, 20
    out dx, al

    ;sky: index 32 se, 172 colours
    mov dx, 0x3C8
    mov al, 32
    out dx, al
    mov si, [pal1]
    mov word [seglen], 172
    call grad

    ;land: index 204 se, 28 colours
    mov dx, 0x3C8
    mov al, 204
    out dx, al
    mov si, [pal2]
    mov word [seglen], 28
    call grad
    ret

grad:
    mov cx, [seglen]
    xor bx, bx
.n:
    push si
    mov di, 3
.c:
    xor ah, ah
    mov al, [si]
    mov bp, ax
    mov al, [si+3]
    xor ah, ah
    sub ax, bp
    imul bx
    idiv word [seglen]
    add ax, bp
    mov dx, 0x3C9
    out dx, al
    inc si
    dec di
    jnz .c
    pop si
    inc bx
    loop .n
    ret

drawsky:
    xor di, di
    mov al, 32
    mov bx, 172
.s:
    mov ah, al
    mov cx, 160
    rep stosw
    inc al
    dec bx
    jnz .s
    ret

drawground:
    mov di, 172*320
    mov al, 204
    mov bx, 28
.g:
    mov ah, al
    mov cx, 160
    rep stosw
    inc al
    dec bx
    jnz .g
    ret

;fillrect

; AX=x BX=y CX=width DX=height SI=colour

fillrect:
    push ax
    push bx
    push cx
    push dx
    push di
    push bp
    mov di, bx
    shl di, 6                ; y*64
    shl bx, 8                ; y*256
    add di, bx               ; y*320
    add di, ax               ; + x
    mov ax, si               ; AL = colour
    mov bp, cx               ; width yaad rakho
.row:
    mov cx, bp
    push di
    rep stosb                ; ek row bharo
    pop di
    add di, 320              ; agli row
    dec dx
    jnz .row
    pop bp
    pop di
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; draws a bitmap, every character is a 2x2 block
; DI=bitmap AX=x BX=y, size in bmpcols/bmprows, bmpopaque=1 fills dots with sky
drawbmp:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    mov [bmpx], ax
    mov bp, [bmprows]
bmprow:
    mov ax, [bmpx]                   ; x back to the left edge every row
    mov cx, [bmpcols]
bmpcol:
    cmp ax, 0                        ; off the left edge?
    jl bmpnext
    cmp ax, 318                      ; off the right edge?
    jg bmpnext
    cmp byte [bmpdino], 0            ; drawing behind the dino?
    je bmpnodino
    call dinohit
    jc bmpnext                       ; the dino is in front here, leave it
bmpnodino:
    mov dl, [di]                     ; current character
    mov si, colmap
bmpfind:
    mov dh, [si]                     ; look it up in the colour table
    cmp dh, 0
    je bmpempty                      ; not in the table: empty
    cmp dh, dl
    je bmpfound
    add si, 2
    jmp bmpfind
bmpfound:
    mov dl, [si+1]                   ; colour of this character
    xor dh, dh
    mov si, dx
    push cx
    mov cx, 2
    mov dx, 2
    call fillrect
    pop cx
    jmp bmpnext
bmpempty:
    cmp byte [bmpopaque], 0          ; transparent: leave what is there
    je bmpnext
    push cx                          ; opaque: paint sky (1 colour per row)
    mov cx, 2
    mov dx, 1
    mov si, bx
    add si, 32                       ; sky colour of row y = 32 + y
    call fillrect
    inc bx
    inc si
    call fillrect
    dec bx
    pop cx
bmpnext:
    inc di                           ; next character
    add ax, 2                        ; next block to the right
    dec cx
    jnz bmpcol
    add bx, 2                        ; next row down
    dec bp
    jnz bmprow
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; carry set if the dino has a pixel in the 2x2 block at AX=x BX=y
; the dino box is 42 wide and 40 high, its top is [dinoy]
dinohit:
    push ax
    push bx
    push cx
    push si
    cmp ax, 30                       ; outside the dino's box?
    jl dhno
    cmp ax, 71
    jg dhno
    mov cx, [dinoy]
    cmp bx, cx
    jl dhno
    add cx, 39
    cmp bx, cx
    jg dhno
    sub ax, 30
    shr ax, 1                        ; ax = dino column
    sub bx, [dinoy]
    shr bx, 1                        ; bx = dino row
    mov si, dino
    cmp byte [ducking], 0
    je dhbody
    mov si, dinoduck
dhbody:
    cmp bx, 15                       ; rows 15-19 are the legs
    jb dhrow
    sub bx, 15
    mov si, dinorun1
    cmp byte [legframe], 0
    je dhrow
    mov si, dinorun2
dhrow:
    mov cx, bx                       ; bx = row*21 = row*16 + row*4 + row
    shl bx, 4
    shl cx, 2
    add bx, cx
    shr cx, 2
    add bx, cx
    add bx, ax                       ; + column
    cmp byte [si+bx], '.'            ; empty there?
    je dhno
    stc
    jmp dhdone
dhno:
    clc
dhdone:
    pop si
    pop cx
    pop bx
    pop ax
    ret

; paints a box in sky colours, used to erase
; AX=x BX=y CX=width DX=height
skyfill:
    push ax
    push bx
    push cx
    push dx
    push si
    cmp ax, 0                        ; starts left of the screen?
    jge sfleftok
    add cx, ax                       ; cut off the part left of x = 0
    xor ax, ax
sfleftok:
    mov si, ax
    add si, cx
    cmp si, 320                      ; goes past the right edge?
    jle sfrightok
    mov cx, 320
    sub cx, ax                       ; cut off the part past x = 319
sfrightok:
    cmp cx, 0                        ; nothing left to paint?
    jle sfdone
sfrow:
    mov si, bx
    add si, 32                       ; sky colour of row y = 32 + y
    push dx
    mov dx, 1
    call fillrect
    pop dx
    inc bx
    dec dx
    jnz sfrow
sfdone:
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; dino body (first 15 rows, standing or ducking) and the current legs, at height [dinoy]
drawdino:
    mov di, dino
    cmp byte [ducking], 0
    je ddbody
    mov di, dinoduck                 ; low head for ducking
ddbody:
    cmp byte [facing], 0
    je ddface
    mov di, dinoflip                 ; looking back to the left
ddface:
    mov ax, 30                       ; x
    mov bx, [dinoy]                  ; y (132 on the ground)
    mov word [bmpcols], 21
    mov word [bmprows], 15
    mov byte [bmpopaque], 0
    call drawbmp
    mov di, dinorun1
    cmp byte [legframe], 0
    je ddlegs
    mov di, dinorun2
ddlegs:
    cmp byte [facing], 0
    je ddlegs2
    mov di, legflip
ddlegs2:
    mov ax, 30
    mov bx, [dinoy]
    add bx, 30                       ; legs start 15 rows down (15*2)
    mov word [bmprows], 5
    call drawbmp
    ret

; moves the road left by roadspeed pixels
; like the book scrolling (7.6) but sideways
scrollroad:
    push ds
    mov ax, 0xA000                   ; DS = ES = screen, so MOVSB copies screen to screen
    mov ds, ax
    mov bx, 172*320                  ; first road row
    mov dx, 12                       ; 12 road rows
srrow:
    mov di, bx                       ; destination: start of the row
    mov si, bx
    add si, [cs:roadspeed]           ; source: 'roadspeed' pixels to the right
    mov cx, 320
    sub cx, [cs:roadspeed]           ; (DS is the screen now, so variables use CS:)
    rep movsb
    add bx, 320                      ; next row
    dec dx
    jnz srrow
    pop ds

    mov ax, [roadspeed]              ; the road has moved forward
    add [roadpos], ax
    mov ax, 320
    sub ax, [roadspeed]              ; new columns on the right edge
srnew:
    call roadcol
    inc ax
    cmp ax, 320
    jb srnew
    ret

; draws one road column at x = AX from the road tile
roadcol:
    push ax
    push bx
    push cx
    push si
    push di
    mov di, ax
    add di, 172*320                  ; screen offset of row 172, column x
    mov si, [roadpos]
    add si, ax
    and si, 63                       ; wrap around the 64-wide tile
    add si, road
    mov cx, 12                       ; 12 rows
    mov bl, 204                      ; ground colour of row 172
rcrow:
    mov al, [si]
    cmp al, '#'
    jne rcnotline
    mov al, 172                      ; '#' = road line (light tan)
    jmp rcput
rcnotline:
    cmp al, '*'
    jne rcnotpebble
    mov al, 112                      ; '*' = pebble (dusty pink)
    jmp rcput
rcnotpebble:
    mov al, bl                       ; '.' = plain ground of this row
rcput:
    mov [es:di], al
    add di, 320                      ; next row down
    add si, 64                       ; next tile row
    inc bl                           ; ground gets darker each row
    loop rcrow
    pop di
    pop si
    pop cx
    pop bx
    pop ax
    ret

; moves cloud rows 20-95 left by 1 pixel with MOVSB
; left pixel goes to the right side so clouds come back
; called from the timer interrupt, so it saves every register it uses
scrollclouds:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push ds
    push es
    cld
    mov ax, 0xA000                   ; DS = ES = screen
    mov ds, ax
    mov es, ax
    mov bx, 20*320                   ; first cloud row
    mov dx, 76                       ; rows 20 to 95
scrow:
    mov al, [bx]                     ; save the leftmost pixel
    mov si, bx
    inc si
    mov di, bx
    mov cx, 319
    rep movsb                        ; shift the row left by 1
    mov [es:di], al                  ; old leftmost pixel goes to x = 319
    add bx, 320
    dec dx
    jnz scrow
    pop es
    pop ds
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

;=================== RANDOM OBSTACLES ===================
; every frame the gap to the next obstacle gets smaller by the road speed;
; when it reaches 0 a free slot (of 3) gets a new obstacle at x = 320:
;   type = random 0..3 -> 0 small cactus, 1 big cactus, 2 low fireball, 3 high fireball
;          (before 15 points only 0..1, so the start is easy)
;   next gap = speed*32 + random 0..127 pixels, so faster runs get longer gaps
; the random numbers come from 'random' (seed = seed*25173 + 13849, seeded from the BIOS clock)
spawncactus:
    mov ax, [roadspeed]
    sub [nextgap], ax                ; road moved, gap gets smaller
    cmp word [nextgap], 0
    jg spdone
    mov bx, 0                        ; find a free cactus slot
spfind:
    cmp byte [cacton+bx], 0
    je spfree
    inc bx
    cmp bx, 3
    jb spfind
    mov word [nextgap], 20           ; all slots busy, try again soon
    jmp spdone
spfree:
    mov byte [cacton+bx], 1
    call random
    and ah, 3                        ; random type: 0 small cactus, 1 big cactus,
    cmp word [score], 15             ; 2 low fireball, 3 high fireball
    jae sptype
    and ah, 1                        ; fireballs only after 15 points
sptype:
    mov [cacttype+bx], ah
    mov si, bx
    shl si, 1                        ; word index
    mov word [cactx+si], 320         ; starts just past the right edge
    call random
    mov al, ah
    xor ah, ah
    and al, 127                      ; random 0-127
    mov dx, [roadspeed]              ; faster game = longer jumps = bigger gaps
    shl dx, 5                        ; speed * 32
    add ax, dx                       ; next gap: speed*32 + 0..127 pixels
    mov [nextgap], ax
spdone:
    ret

; moves obstacles left, draws them and checks for a hit
movecacti:
    mov byte [cactnear], 0
    mov bx, 0                        ; slot number
mcloop:
    cmp byte [cacton+bx], 0
    jne mcactive
    jmp mcnext
mcactive:
    push bx
    mov si, bx
    shl si, 1                        ; si = word index into cactx
    mov ax, [roadspeed]
    sub [cactx+si], ax               ; move left with the road

    mov bl, [cacttype+bx]            ; look up size and bitmap of this type
    xor bh, bh
    shl bx, 1
    mov ax, [cactcols+bx]
    mov [bmpcols], ax
    mov ax, [cactrows+bx]
    mov [bmprows], ax
    mov di, [cactbmp+bx]
    mov dx, [cacty+bx]               ; dx = top y
    mov cx, [bmpcols]
    shl cx, 1                        ; cx = width in pixels
    mov ax, [cactx+si]               ; ax = new x

    ;fully on screen and away from the dino: just slide its pixels left
    cmp ax, 80                       ; near the dino? draw it the slow way
    jl mcslow
    mov bp, ax
    add bp, cx
    add bp, [roadspeed]              ; old right edge = new x + width + speed
    cmp bp, 320                      ; still coming in from the right?
    jg mcslow
    push ax
    push dx
    add ax, [roadspeed]              ; shiftbox wants the old x
    mov bx, dx                       ; y
    mov dx, [bmprows]
    shl dx, 1                        ; height in pixels
    call shiftbox
    pop dx
    pop ax
    jmp mcnohit                      ; too far from the dino to hit it

mcslow:
    push ax                          ; erase the strip it just left (right side)
    push cx
    push dx
    add ax, cx                       ; x + width
    mov bx, dx
    mov cx, [roadspeed]
    mov dx, [bmprows]
    shl dx, 1                        ; height in pixels
    call skyfill
    pop dx
    pop cx
    pop ax

    mov bp, ax
    add bp, cx
    cmp bp, 0                        ; fully off the left edge?
    jg mcvisible
    pop bx
    mov byte [cacton+bx], 0          ; free the slot
    call addpoint                    ; crossed successfully: +1
    jmp mcnext
mcvisible:
    mov bx, dx                       ; draw it, '.' painted with sky
    mov byte [bmpopaque], 1
    mov byte [bmpdino], 1            ; and behind the dino, so the dino is never erased
    call drawbmp
    mov byte [bmpopaque], 0
    mov byte [bmpdino], 0

    mov bp, ax                       ; the erased strip (x + width) only reaches
    add bp, cx                       ; the dino once the cactus is past it,
    cmp bp, 71                       ; then the dino gets redrawn
    jg mcfar
    mov byte [cactnear], 1
mcfar:
    cmp byte [hitcheck], 0           ; collisions turned off?
    je mcnohit
    mov bp, ax
    add bp, 2                        ; cactus left edge (inside the outline)
    cmp bp, 66                       ; dino hitbox right edge
    jge mcnohit
    mov bp, ax
    add bp, cx
    sub bp, 2                        ; cactus right edge
    cmp bp, 32                       ; dino hitbox left edge
    jle mcnohit
    ;up and down: obstacle rows dy+3 .. dy+height-3 against the dino rows
    ;dinoy+6 (standing) or dinoy+14 (ducking) .. dinoy+34 (a little below the feet is allowed)
    mov bp, dx
    add bp, 3                        ; obstacle top
    mov si, [dinoy]
    add si, 34                       ; dino bottom
    cmp bp, si
    jg mcnohit                       ; obstacle is below the dino's feet
    mov bp, [bmprows]
    shl bp, 1
    add bp, dx
    sub bp, 3                        ; obstacle bottom
    mov si, [dinoy]
    add si, 6                        ; standing: top of the head
    cmp byte [ducking], 0
    je mchead
    add si, 8                        ; ducking: the head is 8 rows lower
mchead:
    cmp bp, si
    jl mcnohit                       ; obstacle is above the dino's head
    mov byte [gameover], 1           ; boxes overlap: hit!
mcnohit:
    pop bx
mcnext:
    inc bx
    cmp bx, 3
    jae mcdone
    jmp mcloop
mcdone:
    ret

; slides a box of the screen left by roadspeed pixels and paints
; the strip it leaves on the right with sky, used to move a cactus
; AX=old x BX=y CX=width DX=height
shiftbox:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    mov bp, [roadspeed]
    mov si, bx                       ; keep y
    mov di, bx
    shl di, 6                        ; y*64
    shl bx, 8                        ; y*256
    add di, bx                       ; y*320
    add di, ax                       ; + old x
    sub di, bp                       ; destination = new x
    mov ax, si
    add ax, 32                       ; sky colour of the first row
    mov si, ax
    push ds
    mov ax, 0xA000                   ; DS = ES = screen
    mov ds, ax
    mov ax, si
    mov ah, al                       ; ah = sky colour of this row
sbrow:
    push di
    push cx
    mov si, di
    add si, bp                       ; source = old x
    rep movsb                        ; slide this row of the box left
    mov cx, bp
    mov al, ah
    rep stosb                        ; sky on the strip it left behind
    pop cx
    pop di
    add di, 320                      ; next row
    inc ah                           ; sky colour of the next row
    dec dx
    jnz sbrow
    pop ds
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; random number in AX, seed = seed*25173 + 13849
random:
    push dx
    mov ax, [seed]
    mov dx, 25173
    mul dx
    add ax, 13849
    mov [seed], ax
    pop dx
    ret

; waits for the screen's vertical retrace 'framewait' times
; the VGA status port 3DAh has bit 3 = 1 while the beam goes back to the top
; the screen does this 70 times a second, so 2 waits = 35 frames a second
waitframe:
    push ax
    push cx
    push dx
    mov cx, [framewait]
    mov dx, 0x3DA                    ; VGA status port
wfnext:
wfend:
    in al, dx
    test al, 8                       ; in retrace right now?
    jnz wfend                        ; yes, wait for it to end first
wfstart:
    in al, dx
    test al, 8
    jz wfstart                       ; wait for the next retrace to begin
    loop wfnext
    pop dx
    pop cx
    pop ax
    ret

seg1:   db 15,4,33,  63,48,20
seg2:   db 22,10,30,  2,1,5
seglen  dw 0
segg1:  db 2,14,8,  24,50,28
segg2:  db 6,24,10,  1,6,3
pal1:   dw 0
pal2:   dw 0

dino:   db '..........xx...xx....'
        db '.........x^^x.x^^x...'
        db '..........x^^xxx^^x..'
        db '..........x########x.'
        db '.........x##xx######x'
        db '.........x##oo######x'
        db '.........x##########x'
        db '.........x#####vxvxvx'
        db '.......x.x###+++++#x.'
        db '.x...xx^x######xxxx..'
        db 'x#xxx^x#########xx...'
        db 'x##^x#############x..'
        db 'x###############x#x..'
        db '.x#########++++#xx...'
        db '..xx######++###x.....'
        db '....xx####xx###x.....'
        db '......x##x.x##x......'
        db '......x##x.x##x......'
        db '......x###xx###x.....'
        db '.......xxx..xxx......'

; dino bitmap: 21 columns x 20 rows
; 'x' = black outline and brow     (palette 0)
; '#' = body, forest green         (palette 10: 14,34,16)
; '+' = belly and jaw, light green (palette 13: 26,46,20)
; '^' = horns and back spikes, bone (palette 11: 56,52,38)
; 'o' = eye, red                   (palette 12: 63,10,6)
; 'v' = teeth, white               (palette 15)
; '.' = empty, not drawn
; rows 1-3: horns, row 5: angry brow, row 6: red eye
; row 8: teeth, row 9: lower jaw, rows 10-11: back spikes
; row 12: arm, rows 13-15: tail and belly, rows 16-20: legs and feet
; the game draws rows 1-15 from here and the legs from dinorun1/dinorun2

dinorun1: db '....xx####xx###x.....'
          db '......x##x.x##x......'
          db '......x##x.x###x.....'
          db '......x###x.xxx......'
          db '.......xxx...........'

dinorun2: db '....xx####xx###x.....'
          db '......x##x.x##x......'
          db '......x###xx##x......'
          db '.......xxx.x###x.....'
          db '............xxx......'

; running legs: 2 frames of 21 x 5, they replace dino rows 16-20
; dinorun1 = back foot down, front foot lifted
; dinorun2 = front foot down, back foot lifted

dinoduck: db '.....................'
          db '.....................'
          db '.....................'
          db '.....................'
          db '.....................'
          db '.....................'
          db '.............xx..xx..'
          db '............x^^xx^^x.'
          db '.x...xx^x..x########x'
          db 'x#xxx^x##xx##xx#####x'
          db 'x##^x######x#oo#####x'
          db 'x###########x###vxvxx'
          db 'x##########++x+++++x.'
          db '.x#########++++#xxx..'
          db '..xx######++###x.....'

; ducking body: 21 x 15 like the first 15 rows of 'dino', the head is pushed down
; and forward, the legs come from dinorun1 / dinorun2 as usual

cactus1:  db '...xx...'
          db '..xc+x..'
          db '.xxc+x..'
          db 'xcxc+xx.'
          db 'xcxc+xcx'
          db 'xcxc+xcx'
          db 'xccc+xcx'
          db '.xxc+ccx'
          db '..xc+xx.'
          db '..xc+x..'
          db '..xc+x..'
          db '..xc+x..'
          db '...xx...'

cactus2:  db '....xx....'
          db '...xccx...'
          db '..xcc+cx..'
          db '.xxcc+cx..'
          db 'xcxcc+cxx.'
          db 'xcxcc+cxcx'
          db 'xcxcc+cxcx'
          db 'xcxcc+cxcx'
          db 'xcccc+cxcx'
          db '.xxcc+cccx'
          db '..xcc+cxx.'
          db '..xcc+cx..'
          db '..xcc+cx..'
          db '..xcc+cx..'
          db '..xcc+cx..'
          db '..xcc+cx..'
          db '...xxxx...'

; cactus1 = small cactus, 8 x 13 (16 x 26 pixels)
; cactus2 = big cactus, 10 x 17 (20 x 34 pixels)
; 'x' = black outline, 'c' = cactus green (palette 14), '+' = light stripe (palette 13)

fireball: db '...xxx...y..'
          db '..xrrrx.fyy.'
          db '.xrrdrrxffyy'
          db 'xrrrrdrxfffy'
          db 'xrdrrrrxffyw'
          db '.xrrrdrxffy.'
          db '..xrrrx.fy..'
          db '...xxx...y..'

; fireball: a flying burning rock, 12 x 8 (24 x 16 pixels), flies to the left
; 'r' = rock (palette 20), 'd' = dark rock (21), 'f' = fire (19), 'y' = yellow (9), 'w' = white

bighead:  db '......x..x..x.........'
          db '.....xdxxdxxdx........'
          db '...xxddddddddddxx.....'
          db '..xddddddddxxxdddx....'
          db '.xdddddddddyyoxddddx..'
          db 'xddddddddddddddddddddx'
          db 'xdddddddddddddddddddx.'
          db 'xddddddddddxxxxxxxxx..'
          db 'xdddddddddxv.v.v.v.v..'
          db 'xddddddddx............'
          db 'xddddddddx............'
          db 'xddddddddxv.v.v.v.....'
          db 'xdddddddddxxxxxxxxx...'
          db '.xrrrrrrrrrrrrrrx.....'
          db '..xxxxxxxxxxxxxx......'

; big long-neck dino head for the story: 22 x 15 (44 x 30 pixels), spikes, angry eye, open jaws
; 'd' = dark skin (palette 21), 'r' = light jaw (20), 'y' = yellow eye, 'o' = red pupil, 'v' = teeth

road:     db '################################################################'
          db '.........###.........................##.............#...........'
          db '................................................................'
          db '..........*..**..................................**.............'
          db '.......................................................****.....'
          db '..........**..................................................**'
          db '.......**....*......................***.........................'
          db '............***..*.............**...............................'
          db '..***..........**..................***..........................'
          db '......*..........................................*..............'
          db '..................**....................................**......'
          db '............*....**..........**...........................****..'

; road tile: 64 x 12, repeated along the road (rows 172-183), 1 character = 1 pixel
; '#' = road line (palette 172), '*' = pebble (palette 112), '.' = ground

;colour table for drawbmp: character, palette colour ... 0 = end
colmap:   db 'x', 0                  ; outline: black
          db '#', 10                 ; dino body: green
          db '+', 13                 ; belly / stripe: light green
          db '^', 11                 ; horns and spikes: bone
          db 'o', 12                 ; eye: red
          db 'v', 15                 ; teeth: white
          db 'c', 14                 ; cactus: dark green
          db 'r', 20                 ; rock
          db 'd', 21                 ; dark rock
          db 'f', 19                 ; fire orange
          db 'y', 9                  ; fire yellow
          db 'w', 15                 ; fire white
          db 0

;font: each character is 3x5, '#' = draw, '.' = empty (15 bytes each)
font:   db '###'
        db '#.#'
        db '#.#'
        db '#.#'
        db '###'   ; 0

        db '.#.'
        db '##.'
        db '.#.'
        db '.#.'
        db '###'   ; 1

        db '###'
        db '..#'
        db '###'
        db '#..'
        db '###'   ; 2

        db '###'
        db '..#'
        db '###'
        db '..#'
        db '###'   ; 3

        db '#.#'
        db '#.#'
        db '###'
        db '..#'
        db '..#'   ; 4

        db '###'
        db '#..'
        db '###'
        db '..#'
        db '###'   ; 5

        db '###'
        db '#..'
        db '###'
        db '#.#'
        db '###'   ; 6

        db '###'
        db '..#'
        db '..#'
        db '..#'
        db '..#'   ; 7

        db '###'
        db '#.#'
        db '###'
        db '#.#'
        db '###'   ; 8

        db '###'
        db '#.#'
        db '###'
        db '..#'
        db '###'   ; 9

        db '#.#'
        db '#.#'
        db '###'
        db '#.#'
        db '#.#'   ; 10 = H

        db '###'
        db '.#.'
        db '.#.'
        db '.#.'
        db '###'   ; 11 = I

;score text: each number is a font index: 0-9 = digits, 10 = H, 11 = I, 12 = space, 0FFh = end
numbuf:   db 0, 0, 0, 0, 0                       ; 5 digits made by todigits
hifile:   db 'DINOHI.DAT', 0                     ; the high score is kept in this file

titletxt: db 'DINORUSH', 0
cardtxt:  db 'A GAME BY', 0
riseoff:  dw 60, 50, 41, 33, 26, 20, 15, 11, 7, 4, 2, 1, 0   ; how many rows the land is below its place, per step
msg1:     db 'HELP ME FIND MY HOME', 0
overtxt:  db 'GAME OVER', 0
subtxt:   db 'BEYOND EXTINCTION', 0
namestxt: db '25L-0776 & 25L-0750', 0           ; roll numbers
peopletxt: db 'ZUNAIRA SHAKEEL & BEHZAD MIRZA', 0  ; same order as the roll numbers
semtxt:   db 'SEMESTER 3   SECTION BCS-3C', 0
infotxt:  db 'UP jump DOWN duck ESC exit', 0     ; 26 chars
starttxt: db 'Press any key to start', 0         ; 22 chars
yourtxt:  db 'YOUR SCORE', 0
exittxt:  db 'Press any key to exit', 0          ; 21 chars
newtxt:   db 'NEW HIGH SCORE', 0
esctxt1:  db 'Are you sure you want to exit the game?', 0
esctxt2:  db 'Y = exit, any other key = resume', 0

;small 3x5 font for the bottom text boxes, order = sfchars
%macro G 5
    db %1, %2, %3, %4, %5
%endmacro
sfchars:  db 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-&/|', 0
sfglyphs:
    G '.#.','#.#','###','#.#','#.#'   ; A
    G '##.','#.#','##.','#.#','##.'   ; B
    G '.##','#..','#..','#..','.##'   ; C
    G '##.','#.#','#.#','#.#','##.'   ; D
    G '###','#..','##.','#..','###'   ; E
    G '###','#..','##.','#..','#..'   ; F
    G '.##','#..','#.#','#.#','.##'   ; G
    G '#.#','#.#','###','#.#','#.#'   ; H
    G '###','.#.','.#.','.#.','###'   ; I
    G '..#','..#','..#','#.#','.#.'   ; J
    G '#.#','#.#','##.','#.#','#.#'   ; K
    G '#..','#..','#..','#..','###'   ; L
    G '#.#','###','###','#.#','#.#'   ; M
    G '##.','#.#','#.#','#.#','#.#'   ; N
    G '.#.','#.#','#.#','#.#','.#.'   ; O
    G '##.','#.#','##.','#..','#..'   ; P
    G '.#.','#.#','#.#','##.','.##'   ; Q
    G '##.','#.#','##.','#.#','#.#'   ; R
    G '.##','#..','.#.','..#','##.'   ; S
    G '###','.#.','.#.','.#.','.#.'   ; T
    G '#.#','#.#','#.#','#.#','###'   ; U
    G '#.#','#.#','#.#','#.#','.#.'   ; V
    G '#.#','#.#','###','###','#.#'   ; W
    G '#.#','#.#','.#.','#.#','#.#'   ; X
    G '#.#','#.#','.#.','.#.','.#.'   ; Y
    G '###','..#','.#.','#..','###'   ; Z
    G '###','#.#','#.#','#.#','###'   ; 0
    G '.#.','##.','.#.','.#.','###'   ; 1
    G '###','..#','###','#..','###'   ; 2
    G '###','..#','###','..#','###'   ; 3
    G '#.#','#.#','###','..#','..#'   ; 4
    G '###','#..','###','..#','###'   ; 5
    G '###','#..','###','#.#','###'   ; 6
    G '###','..#','..#','..#','..#'   ; 7
    G '###','#.#','###','#.#','###'   ; 8
    G '###','#.#','###','..#','###'   ; 9
    G '...','...','###','...','...'   ; -
    G '.#.','#.#','.#.','#.#','.##'   ; &
    G '..#','..#','.#.','#..','#..'   ; /
    G '.#.','.#.','.#.','.#.','.#.'   ; |

;big letters: 5 x 7 each, in the order of the 'letters' table
letters:  db 'DINORUSHGAMEV'
glyphs:
    db '####.'
    db '#...#'
    db '#...#'
    db '#...#'
    db '#...#'
    db '#...#'
    db '####.'   ; D

    db '#####'
    db '..#..'
    db '..#..'
    db '..#..'
    db '..#..'
    db '..#..'
    db '#####'   ; I

    db '#...#'
    db '##..#'
    db '#.#.#'
    db '#.#.#'
    db '#..##'
    db '#...#'
    db '#...#'   ; N

    db '.###.'
    db '#...#'
    db '#...#'
    db '#...#'
    db '#...#'
    db '#...#'
    db '.###.'   ; O

    db '####.'
    db '#...#'
    db '#...#'
    db '####.'
    db '#.#..'
    db '#..#.'
    db '#...#'   ; R

    db '#...#'
    db '#...#'
    db '#...#'
    db '#...#'
    db '#...#'
    db '#...#'
    db '.###.'   ; U

    db '.####'
    db '#....'
    db '#....'
    db '.###.'
    db '....#'
    db '....#'
    db '####.'   ; S

    db '#...#'
    db '#...#'
    db '#...#'
    db '#####'
    db '#...#'
    db '#...#'
    db '#...#'   ; H

    db '.###.'
    db '#...#'
    db '#....'
    db '#.###'
    db '#...#'
    db '#...#'
    db '.###.'   ; G

    db '.###.'
    db '#...#'
    db '#...#'
    db '#####'
    db '#...#'
    db '#...#'
    db '#...#'   ; A

    db '#...#'
    db '##.##'
    db '#.#.#'
    db '#.#.#'
    db '#...#'
    db '#...#'
    db '#...#'   ; M

    db '#####'
    db '#....'
    db '#....'
    db '####.'
    db '#....'
    db '#....'
    db '#####'   ; E

    db '#...#'
    db '#...#'
    db '#...#'
    db '#...#'
    db '#...#'
    db '.#.#.'
    db '..#..'   ; V

; height of the dino above the ground in every frame of the jump (rises fast, stays, falls)
jumptab:  dw 8, 16, 22, 26, 30, 32, 34, 36, 36, 36, 36, 36, 36, 36, 36
          dw 34, 32, 30, 26, 22, 16, 8, 0
; all heights are even: cacti sit on even rows and dinohit works in 2x2 blocks

;game settings: change these to tune the game
roadspeed:  dw 4                     ; road and cacti move this many pixels per frame (keep it even)
cloudrate:  dw 2                     ; clouds move 1 pixel every this many timer ticks (18 ticks a second)
legrate:    dw 4                     ; legs swap every this many frames
framewait:  dw 2                     ; screen refreshes per frame (70/2 = 35 frames a second), bigger = slower
hitcheck:   db 1                     ; 1 = collisions on, 0 = off (for testing)

;game state
cltog:      db 0                     ; toggles every frame, menu clouds move on every 2nd one
cloudtick:  dw 0                     ; timer ticks since clouds last moved
quitreq:    db 0                     ; 1 = the player said Y to the exit question
legtick:    dw 0                     ; frames since legs last swapped
legframe:   db 0                     ; which leg frame is showing: 0 or 1
roadpos:    dw 0                     ; how far the road has moved in total
gameover:   db 0                     ; 1 = dino hit a cactus
cactnear:   db 0                     ; 1 = a cactus is close to the dino this frame
seed:       dw 0                     ; random number seed
nextgap:    dw 400                   ; pixels of road until the next cactus
escflag:    db 0                     ; 1 = ESC was pressed
jumping:    db 0                     ; 1 = dino is in a jump
jumpstep:   dw 0                     ; frame number inside the jump
jumpoff:    dw 0                     ; how many pixels the dino is above the ground
dinoy:      dw 132                   ; top y of the dino
blitopq:    db 0                     ; 1 = dinoblit paints sky around the dino
txtcol:     db 15                    ; colour of printed text
oldint8:    dw 0, 0                  ; old timer handler (offset, segment)
oldint9:    dw 0, 0                  ; old keyboard handler (offset, segment)
hooked:     db 0                     ; 1 = our int 8 / int 9 handlers are in
duckkey:    db 0                     ; 1 = down arrow is held (set by int 9)
ducking:    db 0                     ; 1 = the dino is drawn ducking
score:      dw 0                     ; current score
hiscore:    dw 0                     ; best score, from DINOHI.DAT
newrec:     db 0                     ; 1 = this run beat the high score
rampcnt:    dw 0                     ; frames until full running speed
beepleft:   dw 0                     ; frames until the speaker goes off
facing:     db 0                     ; 1 = the dino looks to the left (story only)
bigx:       dw 0                     ; x of the big dino's head (story only)
dinopixtab: dw dinopix0, dinopix1, dinopix2, dinopix3, dinopix4

;cacti: up to 3 on screen at once
cacton:     db 0, 0, 0               ; 1 = this slot has a cactus
cacttype:   db 0, 0, 0               ; 0 = small, 1 = big
cactx:      dw 0, 0, 0               ; x position (can go below 0)

;obstacle types: 0 = small cactus, 1 = big cactus, 2 = low fireball, 3 = high fireball
cactbmp:    dw cactus1, cactus2, fireball, fireball
cactcols:   dw 8, 10, 12, 12         ; columns
cactrows:   dw 13, 17, 8, 8          ; rows
cacty:      dw 146, 138, 152, 128    ; top y: cacti stand on the ground (172 - rows*2),
                                     ; low fireball = jump over it, high fireball = duck under it

;drawbmp settings
bmpcols:    dw 0
bmprows:    dw 0
bmpopaque:  db 0
bmpdino:    db 0                     ; 1 = skip blocks where the dino has a pixel
bmpx:       dw 0

;big letter settings
gx:         dw 0
gcols:      dw 0
grows:      dw 0
gscale:     dw 6
gcol:       dw 16
wx:         dw 0
tx:         dw 0                     ; small text x
popcx:      dw 0                     ; popbox centre x
popcy:      dw 0                     ; popbox centre y
popw:       dw 0                     ; popbox final half width
poph:       dw 0                     ; popbox final half height
ty:         dw 0                     ; small text y
wy:         dw 0

;big buffers: uninitialised, they are not stored in the .COM file
section .bss
palbuf:     resb 768                 ; copy of the 256 palette colours for the fade
savebuf:    resb 5120                ; copy of screen rows 96-111 for the ESC question
dinopix0:   resb 1680                ; dino pixels, running, leg frame 0 (42 x 40)
dinopix1:   resb 1680                ; running, leg frame 1
dinopix2:   resb 1680                ; ducking, leg frame 0
dinopix3:   resb 1680                ; ducking, leg frame 1
dinopix4:   resb 1680                ; facing left, scared
dinoflip:   resb 315                 ; mirrored dino body (21 x 15)
legflip:    resb 105                 ; mirrored legs (21 x 5)