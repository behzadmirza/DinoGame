[org 0x100]
jmp start

pspEndSegment equ 2
pauseBufferOffset equ 0x1000
pauseBufferParagraphs equ 320*200/16
catchWidth equ 84
catchHeight equ 40
briefX equ 148
briefY equ 20
briefWidth equ 168
briefHeight equ 144
openingY equ 76
openingWidth equ 88
openingHeight equ 96

; macro: x, y, w, h, colour
%macro RECT 5
    mov ax, %1
    mov bx, %2
    mov cx, %3
    mov dx, %4
    mov si, %5
    call fillrect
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

%macro CARD 4
    mov si, %1
    mov dx, %2*256+%3
    mov bl, %4
    call cardline
%endmacro

%macro BRIEF 3
    mov si, %1
    mov dx, %2*256+20
    mov byte [txtcol], %3
    call setcursor
    call printstr
%endmacro

%macro PANEL 5
    mov ax, %1*256+32
    mov di, %2*160+%3*2
    mov cx, %4
    mov dx, %5
    call cardfill
%endmacro

; MAIN: only a sequence of function calls
start:
    call initpausebuf
    call initvideo                   ; graphics mode 13h
    call setpal                      ; sunset colours
    call setdinopal                  ; dino, cactus, text colours
    call makeflip                    ; mirrored dino for looking back
    call loadhi                      ; high score from DINOHI.DAT (DOS file services)
    call resetstate                  ; score 0, no obstacles, slow start
    call buildgame                   ; main screen: road, clouds, dino, score
    call readpal
    call titlescreen                 ; NEW: logo, best score, jingle, fades in and out
    call openingscene
    call wakeguardian
    call introscreen
    call chase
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

introscreen:
    call savebrief
    RECT briefX, briefY, briefWidth, briefHeight, 16
    RECT briefX+2, briefY+2, briefWidth-4, briefHeight-4, 17
    RECT briefX+8, 43, briefWidth-16, 1, 16
    RECT briefX+8, 83, briefWidth-16, 1, 16
    RECT briefX+8, 132, briefWidth-16, 16, 18
    BRIEF titletxt, 3, 16
    BRIEF subtxt, 4, 15
    BRIEF briefingtxt, 6, 16
    BRIEF jumptxt, 7, 15
    BRIEF duckt, 8, 15
    BRIEF othercontrolstxt, 9, 15
    BRIEF playerone, 11, 15
    BRIEF rollone, 12, 9
    BRIEF playertwo, 13, 15
    BRIEF rolltwo, 14, 9
    BRIEF semtxt, 15, 15
    BRIEF starttxt, 17, 15
    mov byte [txtcol], 15
    call flushkeys
.wait:
    xor ah, ah
    int 0x16
    cmp al, 13
    jne .wait
    jmp restorebrief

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
    jne pgstop
    cmp byte [crashed], 0
    je pgloop
pgstop:
    call unhook
    call speakeroff
    cmp byte [crashed], 0
    je pgdone
    call caughtscene
pgdone:
    ret

; one frame of the game
gameframe:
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
    je gfscene
    mov byte [blitopq], 0            ; then draw the dino again on top
    call dinoblit
gfscene:
    cmp byte [crashed], 0
    jne gfdone
    call updatescene
gfdone:
    ret                              ; (clouds are moved by the timer interrupt)

speedramp:
    cmp word [rampcnt], 0
    je srscore
    dec word [rampcnt]
    jnz srdone
srscore:
    mov ax, 4
    cmp word [score], 10
    jb srapply
    add ax, 2
    cmp word [score], 20
    jb srapply
    add ax, 2
srapply:
    mov [roadspeed], ax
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

; text mode and back to DOS
exitgame:
    call speakeroff
    call inittext
    mov ax, 0x4C00
    int 0x21

;keyboard handler (int 9)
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
    cmp al, 0x32
    je kbmusic
    cmp al, 0xB2
    je kbmusicup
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
kbmusic:
    cmp byte [cs:musickey], 0
    jne kbend
    mov byte [cs:musickey], 1
    cmp byte [cs:paused], 0
    jne kbend
    xor byte [cs:musicmuted], 1
    cmp word [cs:beepleft], 0
    jne kbend
    call musicrender
    jmp kbend
kbmusicup:
    mov byte [cs:musickey], 0
    jmp kbend
kbjump:
    cmp byte [cs:jumping], 0         ; already in the air? ignore
    jne kbend
    mov byte [cs:jumping], 1
kbend:
    in al, 0x61
    mov ah, al
    or al, 0x80
    out 0x61, al
    mov al, ah
    out 0x61, al
    mov al, 0x20
    out 0x20, al
    pop ax
    iret

;timer handler (int 8), comes about 18 times a second (book example 9.7)
;every 'cloudrate' ticks it moves the clouds itself, so they have their own speed
timerisr:
    push ax
    cmp byte [cs:paused], 0
    jne tmend
    cmp byte [cs:cheerticks], 0
    je tmcloud
    dec byte [cs:cheerticks]
tmcloud:
    mov ax, [cs:cloudtick]
    inc ax
    mov [cs:cloudtick], ax
    cmp ax, [cs:cloudrate]
    jb tmmusic
    mov word [cs:cloudtick], 0
    call scrollclouds                ; clouds move inside the timer interrupt
tmmusic:
    call musictick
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
    mov byte [musickey], 0
    mov ax, 0xA000
    mov es, ax
uhdone:
    ret

; ---------- TITLE SCREEN ----------
titlescreen:
    call titledraw
    call fadein
    mov si, jingletitle
    call playjingle
    call flushkeys
tsloop:
    call prompton
    mov cx, 18
    call waitkeyframes
    jc tsgo
    call promptoff
    mov cx, 10
    call waitkeyframes
    jnc tsloop
tsgo:
    call flushkeys
    call fadeout
    call buildgame                   ; fresh game screen while the screen is black
    call fadein
    ret

titledraw:
    RECT 40, 16, 240, 104, 16        ; gold border
    RECT 42, 18, 236, 100, 17        ; plum inside
    mov word [gscale], 4
    mov word [gcols], 3
    mov word [grows], 5
    mov word [gcol], 19              ; orange shadow
    mov ax, 100
    mov bx, 28
    call drawtitleword
    mov word [gcol], 16              ; gold letters
    mov ax, 98
    mov bx, 26
    call drawtitleword
    RECT 56, 70, 208, 1, 16
    mov byte [txtcol], 15
    mov dx, 0x070C
    call setcursor
    mov si, subtxt
    call printstr
    mov byte [txtcol], 16
    mov dx, 0x090C
    call setcursor
    mov si, besttxt
    call printstr
    push word [hiscore]
    call todigits
    mov cx, 5
    mov si, numbuf
tdd:
    lodsb
    add al, '0'
    mov ah, 0x0E
    mov bh, 0
    mov bl, [txtcol]
    push cx
    int 0x10
    pop cx
    loop tdd
    mov byte [txtcol], 9
    mov dx, 0x0D0C
    call setcursor
    mov si, creditstxt
    call printstr
    mov byte [txtcol], 15
    ret

; AX=x BX=y, gscale/gcol already set, draws the DINORUSH logo
drawtitleword:
    mov di, titleglyphs
; DI = list of font indexes, 0xFE = space, 0xFF = end (DI is kept)
drawword:
    push ax
    push dx
    push si
    push di
dtw:
    mov dl, [di]
    cmp dl, 0xFF
    je dtwdone
    cmp dl, 0xFE
    je dtwspace
    xor dh, dh
    mov si, dx
    shl si, 4
    sub si, dx                       ; glyph*15
    add si, font
    call drawglyph
dtwspace:
    add ax, 16
    inc di
    jmp dtw
dtwdone:
    pop di
    pop si
    pop dx
    pop ax
    ret

prompton:
    mov byte [txtcol], 15
    mov dx, 0x0B0D
    call setcursor
    mov si, presstxt
    jmp printstr

promptoff:
    RECT 52, 88, 216, 8, 17
    ret

; waits CX frames, CF = 1 if a key was pressed meanwhile
waitkeyframes:
wkl:
    mov ah, 1
    int 0x16
    jnz wkkey
    call waitframe
    loop wkl
    clc
    ret
wkkey:
    stc
    ret

; fade to black (the opposite of fadein)
fadeout:
    push bx
    push cx
    mov bl, 16
fol:
    call fadeto
    mov cx, 1
    call delayf
    dec bl
    jns fol
    pop cx
    pop bx
    ret

; ---------- JINGLES ----------
; SI = table of NOTE divisor, frames; ends with NOTE 0,0 (divisor 0 = rest)
playjingle:
    push ax
    push bx
    push cx
pjnext:
    lodsw
    mov bl, [si]
    inc si
    test bl, bl
    jz pjend
    test ax, ax
    jz pjrest
    call tone
    jmp pjwait
pjrest:
    call speakeroff
pjwait:
    mov cl, bl
    xor ch, ch
    call delayf
    jmp pjnext
pjend:
    call speakeroff
    pop cx
    pop bx
    pop ax
    ret

; score counts up in big gold digits, a tick for every step
countscore:
    push ax
    push bx
    push cx
    push dx
    mov ax, [score]
    shr ax, 5
    inc ax
    mov bx, ax                       ; step size
    xor dx, dx                       ; number shown now
cnloop:
    push dx
    call bigscore
    cmp dx, [score]
    jae cndone
    add dx, bx
    cmp dx, [score]
    jbe cnok
    mov dx, [score]
cnok:
    mov ax, 3500
    call tone
    call waitframe
    call speakeroff
    jmp cnloop
cndone:
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; push number / call bigscore: 5 big gold digits in the end box
bigscore:
    push bp
    mov bp, sp
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push word [bp+4]
    call todigits
    RECT 118, 72, 84, 24, 17         ; erase the old digits
    mov word [gscale], 4
    mov word [gcols], 3
    mov word [grows], 5
    mov word [gcol], 16
    mov ax, 122
    mov bx, 74
    xor di, di
bsl:
    mov dl, [numbuf+di]
    xor dh, dh
    mov si, dx
    shl si, 4
    sub si, dx
    add si, font
    call drawglyph
    add ax, 16
    inc di
    cmp di, 5
    jb bsl
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    pop bp
    ret 2

; the end box (same look as the title): heading, line, label
enddraw:
    RECT 40, 24, 240, 104, 16        ; gold border
    RECT 42, 26, 236, 100, 17        ; plum inside
    mov word [gscale], 4
    mov word [gcols], 3
    mov word [grows], 5
    mov di, overglyphs
    cmp byte [quitreq], 0
    je edword
    mov di, quitglyphs
edword:
    mov word [gcol], 19              ; orange shadow
    mov ax, 92
    mov bx, 36
    call drawword
    mov word [gcol], 16              ; gold letters
    mov ax, 90
    mov bx, 34
    call drawword
    RECT 56, 60, 208, 1, 16
    mov byte [txtcol], 15
    mov dx, 0x080D
    call setcursor
    mov si, clearedtxt
    call printstr
    ret

; the line under the score: new record, caught, or quit
showresult:
    cmp byte [newrec], 0
    je srnorec
    mov byte [txtcol], 16
    mov dx, 0x0C0D
    mov si, newtxt
    jmp srprint
srnorec:
    mov byte [txtcol], 15
    mov dx, 0x0C09
    mov si, caughttxt
    cmp byte [crashed], 0
    jne srprint
    mov dx, 0x0C0A
    mov si, quitsub
srprint:
    call setcursor
    call printstr
    mov byte [txtcol], 15
    ret

; GAME SETUP
fadein:
    push bx
    push cx
    mov bl, 0
fi1:
    call fadeto
    mov cx, 1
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
    mov [scenescore], ax
    mov [jumpstep], ax
    mov [legtick], ax
    mov [beepleft], ax
    mov [musicindex], ax
    mov [musicpitch], ax
    mov [musicleft], al
    mov [musickey], al
    mov [musicmuted], al
    mov [scorechime], al
    mov [paused], al
    mov [roadpos], ax
    mov [legframe], al
    mov [crashed], al
    mov [night], al
    mov [cheerticks], al
    mov [cheervisible], al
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
    mov word [dinox], 30
    ret

; the whole game screen: sky, road, clouds, dino and the score line
buildgame:
    call drawscene
    CLOUD 20,  25, 5, 8              ; x, y, size, colour: pink, medium
    CLOUD 130, 46, 3, 8              ; pink, small
    CLOUD 220, 22, 6, 9              ; yellow, big
    CLOUD 60,  62, 4, 9              ; yellow, small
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

addpoint:
    cmp word [score], 0xFFFF
    je apdone
    inc word [score]
    call drawscore
    push ax
    push cx
    mov ax, 2275
    mov cx, 2
    call beep
    mov byte [scorechime], 1
    pop cx
    pop ax
apdone:
    ret

updatescene:
    mov ax, [score]
    cmp ax, [scenescore]
    je uscheckcheer
    mov [scenescore], ax
    xor dx, dx
    mov bx, 10
    div bx
    and al, 1
    cmp al, [night]
    je uscheer
    mov [night], al
    push dx
    test al, al
    jz usday
    call setnight
    jmp ussavepal
usday:
    call setpal
ussavepal:
    call readpal
    pop dx
uscheer:
    test dx, dx
    jz showcheer
    cmp dx, 5
    je showcheer
uscheckcheer:
    cmp byte [cheerticks], 0
    je clearcheer
    ret

showcheer:
    call clearcheer
    call random
    mov al, ah
    and ax, 3
    mov bx, ax
    shl bx, 1
    mov si, [cheertexts+bx]
    mov dx, 0x0101
    call setcursor
    call printstr
    mov byte [cheervisible], 1
    mov byte [cheerticks], 36
    ret

clearcheer:
    cmp byte [cheervisible], 0
    je ccdone
    mov byte [cheervisible], 0
    mov byte [cheerticks], 0
    mov ax, 8
    mov bx, 8
    mov cx, 128
    mov dx, 8
    call skyfill
ccdone:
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

; SOUND (PC speaker = PIT channel 2)
; AX = PIT divisor (1193180 / frequency), CX = how many frames it plays
beep:
    mov byte [scorechime], 0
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

beeptick:
    cmp word [beepleft], 0
    je btdone
    dec word [beepleft]
    jnz btdone
    cmp byte [scorechime], 0
    je btresume
    push ax
    push cx
    mov ax, 1703
    mov cx, 2
    call beep
    pop cx
    pop ax
    ret
btresume:
    pushf
    cli
    call musicrender
    popf
btdone:
    ret

musictick:
    cmp byte [cs:paused], 0
    jne mtdone
    cmp byte [cs:crashed], 0
    jne mtdone
    cmp byte [cs:musicleft], 0
    je mtnext
    dec byte [cs:musicleft]
    jnz mtdone
mtnext:
    push bx
    mov bx, [cs:musicindex]
    mov ax, [cs:melody+bx]
    mov [cs:musicpitch], ax
    mov al, [cs:melody+bx+2]
    mov [cs:musicleft], al
    add bx, 3
    cmp bx, melodyend-melody
    jb mtstore
    xor bx, bx
mtstore:
    mov [cs:musicindex], bx
    pop bx
    cmp word [cs:beepleft], 0
    jne mtdone
    call musicrender
mtdone:
    ret

musicrender:
    cmp byte [cs:hooked], 0
    je speakeroff
    cmp byte [cs:crashed], 0
    jne speakeroff
    cmp byte [cs:musicmuted], 0
    jne speakeroff
    push ax
    mov ax, [cs:musicpitch]
    test ax, ax
    jz mrrest
    call tone
    pop ax
    ret
mrrest:
    pop ax
    jmp speakeroff

speakeroff:
    push ax
    in al, 0x61
    and al, 0xFC                     ; clear the two speaker bits
    out 0x61, al
    pop ax
    ret

openingscene:
    mov si, titletxt
    mov dx, 0x0001
    call setcursor
    call printstr
    mov si, sleeptxt
    call openingcaption
    mov cx, 20
    call delayf
    mov word [bigx], -44
    mov word [bigy], 90
.arrive:
    call waitframe
    call drawangry
    cmp word [bigx], 18
    je .ready
    add word [bigx], 2
    jmp .arrive
.ready:
    ret

openingcaption:
    call erasecaption
    mov dx, 0x0101
    call setcursor
    jmp printstr

erasecaption:
    mov ax, 8
    mov bx, 8
    mov cx, 176
    mov dx, 8
    jmp skyfill

wakeguardian:
    mov si, riledtxt
    call openingcaption
    mov byte [facing], 1
    mov byte [blitopq], 1
    call dinoblit
    RECT 39, 121, 9, 10, 15
    RECT 43, 122, 2, 5, 12
    RECT 43, 128, 2, 2, 12
    mov ax, 8000
    mov cx, 16
    call beep
    mov cx, 24
chroar:
    call waitframe
    call beeptick
    loop chroar
    mov ax, 39
    mov bx, 121
    mov cx, 9
    mov dx, 10
    call skyfill
    call startledhop
    mov si, runtxt
    call openingcaption
    mov byte [facing], 0
    mov byte [leadleft], 20
chlead:
    call waitframe
    call scrollroad
    test byte [leadleft], 1
    jnz chadvance
    xor byte [legframe], 1
    call dinoblit
chadvance:
    test byte [leadleft], 3
    jnz chleadtick
    add word [bigx], 3
    add word [bigy], 2
    call drawangry
chleadtick:
    dec byte [leadleft]
    jnz chlead
    ret

chase:
chout:
    call waitframe
    call scrollroad
    xor byte [legframe], 1
    call dinoblit
    sub word [bigx], 6
    call drawangry
    cmp word [bigx], -44
    jg chout
    jmp erasecaption

startledhop:
    call clearbox
    call saveopening
    mov byte [blitopq], 0
    mov si, hopheights
    mov ax, 1900
    mov cx, 2
    call beep
.frame:
    push si
    call restoreopening
    pop si
    lodsb
    xor ah, ah
    mov bx, 132
    sub bx, ax
    mov [dinoy], bx
    cmp si, hopturn
    jb .paint
    mov byte [facing], 0
.paint:
    call dinoblit
    mov cx, 2
.hang:
    call waitframe
    call beeptick
    loop .hang
    cmp si, hopend
    jb .frame
    mov byte [blitopq], 1
    ret

drawangry:
    call drawbig
    cmp word [bigx], -16
    jl .done
    mov ax, [bigx]
    add ax, 23
    mov bx, [bigy]
    add bx, 9
    RECT ax, bx, 2, 3, 12
    sub ax, 3
    sub bx, 2
    RECT ax, bx, 5, 2, 0
.done:
    ret

drawbig:
    xor ax, ax
    mov bx, 86
    mov cx, 84
    mov dx, 46
    call skyfill
paintbig:
    mov cx, [bigx]                   ; neck width = head x + 2
    add cx, 2
    cmp cx, 0
    jle dbghead                      ; head still off the screen: no neck yet
    xor ax, ax
    mov bx, [bigy]
    add bx, 10
    mov dx, 1
    mov si, 0
    call fillrect                    ; black top line of the neck
    add bx, 15
    call fillrect                    ; black bottom line
    sub bx, 14
    mov dx, 14
    mov si, 21
    call fillrect                    ; thick dark neck
    add bx, 9
    mov dx, 3
    mov si, 20
    call fillrect                    ; lighter belly stripe along the neck
dbghead:
    mov di, bighead
    mov ax, [bigx]
    mov bx, [bigy]
    mov word [bmpcols], 22
    mov word [bmprows], 15
    mov byte [bmpopaque], 0
    call drawbmp                     ; drawbmp skips the part left of x = 0
    ret

caughtscene:
    call clearcheer
    mov si, stumbledtxt
    call openingcaption
    mov cx, 12
    call delayf
    mov ax, [dinoy]
    add ax, 4
    mov [bigy], ax
    mov ax, [dinoy]
    mov bx, 320
    mul bx
    mov [catchrow], ax
    call savecatch
    mov word [bigx], -44
    mov ax, 12000
    call tone
catchapproach:
    call waitframe
    call restorecatch
    call paintbig
    add word [bigx], 4
    cmp word [bigx], 36
    jl catchapproach
catchimpact:
    call waitframe
    call restorecatch
    call clearbox
    call redrawobstacles
    call paintbig
    mov si, impacttxt
    call openingcaption
    mov bl, 8
    call fadeto
    mov ax, 4800
    mov cx, 6
    call beep
    mov cx, 6
catchflash:
    call waitframe
    call beeptick
    loop catchflash
    mov bl, 16
    call fadeto
    mov cx, 24
    call delayf
    ret

savecatch:
    mov si, [catchrow]
    mov di, savebuf
    mov bx, 320-catchWidth
    xor dx, dx
    mov ax, catchHeight
    mov cx, catchWidth/2
    jmp savescreenrows

saveopening:
    mov si, openingY*320
    mov di, briefbuf
    mov bx, 320-openingWidth
    xor dx, dx
    mov ax, openingHeight
    mov cx, openingWidth/2
    jmp savescreenrows

savebrief:
    mov si, briefY*320+briefX
    mov di, briefbuf
    mov bx, 320-briefWidth
    xor dx, dx
    mov ax, briefHeight
    mov cx, briefWidth/2
savescreenrows:
    push ds
    push es
    push es
    pop ds
    push cs
    pop es
    call copyrows
    pop es
    pop ds
    ret

restorecatch:
    mov si, savebuf
    mov di, [catchrow]
    xor bx, bx
    mov dx, 320-catchWidth
    mov ax, catchHeight
    mov cx, catchWidth/2
    jmp copyrows

restoreopening:
    mov si, briefbuf
    mov di, openingY*320
    xor bx, bx
    mov dx, 320-openingWidth
    mov ax, openingHeight
    mov cx, openingWidth/2
    jmp copyrows

restorebrief:
    mov si, briefbuf
    mov di, briefY*320+briefX
    xor bx, bx
    mov dx, 320-briefWidth
    mov ax, briefHeight
    mov cx, briefWidth/2
copyrows:
    push cx
    rep movsw
    pop cx
    add si, bx
    add di, dx
    dec ax
    jnz copyrows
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
    add si, 20
frcol:
    mov al, [si]
    mov [di], al
    dec si                           ; source goes right to left
    inc di                           ; destination goes left to right
    loop frcol
    add si, 22
    pop cx
    loop frrow
    ret

; big round eyes for the scared pose (the dino faces left)
wideeyes:
    RECT 43, 138, 6, 8, 0            ; black ring
    RECT 44, 139, 4, 6, 15           ; white eye
    RECT 44, 141, 2, 2, 12           ; red pupil, looking left
    ret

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

; waits CX frames (about 35 frames = 1 second), CX must not be 0
delayf:
    push cx
delayloop:
    call waitframe
    loop delayloop
    pop cx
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

inittext:
    mov ax, 0x0003
    int 0x10
    ret

initpausebuf:
    mov ax, [pspEndSegment]
    mov bx, cs
    sub ax, bx
    jc ipbdone
    cmp ax, pauseBufferOffset + pauseBufferParagraphs
    jb ipbdone
    add bx, pauseBufferOffset
    mov [pausebufseg], bx
ipbdone:
    ret

waitfreshkey:
    call flushkeys
    xor ah, ah
    int 0x16
    ret

drawcard:
    call inittext
    mov ax, 0x0100
    mov cx, 0x2000
    int 0x10
    mov ax, 0xB800
    mov es, ax
    cld
    PANEL 0x08, 0, 0, 80, 25
    PANEL 0x03, 2, 10, 60, 20
    PANEL 0x17, 3, 11, 58, 18
    PANEL 0x3F, 4, 12, 56, 1
    mov ax, 0x03CD
    mov di, 2*160+10*2
    mov cx, 60
    mov dx, 1
    call cardfill
    mov di, 21*160+10*2
    mov cx, 60
    mov dx, 1
    jmp cardfill

cardfill:
    push cx
    push di
    rep stosw
    pop di
    pop cx
    add di, 160
    dec dx
    jnz cardfill
    ret

cardline:
    xor ax, ax
    mov al, dh
    mov cl, 160
    mul cl
    mov di, ax
    xor ax, ax
    mov al, dl
    shl ax, 1
    add di, ax
    mov ah, bl
.next:
    lodsb
    test al, al
    jz .done
    stosw
    jmp .next
.done:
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

savegame:
    push ds
    push es
    mov ax, 0xA000
    mov ds, ax
    mov es, [cs:pausebufseg]
    call copygame
    pop es
    pop ds
    ret

restoregame:
    call initvideo
    mov bl, 16
    call fadeto
    push ds
    mov ds, [pausebufseg]
    call copygame
    pop ds
    ret

copygame:
    xor si, si
    xor di, di
    mov cx, 32000
    rep movsw
    ret

; ESC was pressed: ask, Y = leave, anything else = continue
escscreen:
    mov byte [escflag], 0
    mov byte [paused], 1
    mov word [beepleft], 0
    mov byte [scorechime], 0
    call unhook
    call speakeroff
    cmp word [pausebufseg], 0
    je escbar
    call savegame
    call drawcard
    CARD pausedtxt, 4, 13, 0x3F
    CARD esctxt1, 8, 13, 0x1F
    PANEL 0x4F, 11, 13, 24, 1
    CARD youttxt, 11, 15, 0x4F
    PANEL 0x2F, 11, 43, 23, 1
    CARD nbacktxt, 11, 45, 0x2F
    CARD anybacktxt, 14, 13, 0x17
    jmp escanswer
escbar:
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
escanswer:
    call waitfreshkey
    cmp al, 'Y'
    je escyes
    cmp al, 'y'
    je escyes
    cmp word [pausebufseg], 0
    je escstrip
    call restoregame
    jmp escjump
escstrip:
    call restorebar
escjump:
    cmp word [jumpstep], 0           ; a key pressed here must not start a jump
    jne escout
    mov byte [jumping], 0
escout:
    mov byte [escflag], 0            ; ESC used as the answer must not ask again
    mov byte [paused], 0
    call hook
    ret
escyes:
    mov byte [quitreq], 1            ; playgame stops, the end screen shows the score
    ret

; the end screen: same look as the title screen, score counts up with ticks,
; a jingle that fits the result, then about 1 second where keys do nothing
endscreen:
    call checkhi
    call fadeout
    mov byte [facing], 0
    mov byte [ducking], 0
    mov byte [legframe], 0
    mov word [dinoy], 132
    call buildgame                   ; fresh scene while the screen is black
    call enddraw
    call fadein
    call countscore
    call showresult
    cmp byte [newrec], 0
    je esnonew
    mov si, jinglewin
    jmp esplay
esnonew:
    mov si, jinglequit
    cmp byte [crashed], 0
    je esplay
    mov si, jinglelose
esplay:
    call playjingle
    mov cx, 35                       ; about 1 second where keys do nothing
    call delayf
    call flushkeys
esblink:
    mov byte [txtcol], 15
    mov dx, 0x0E09
    call setcursor
    mov si, exittxt
    call printstr
    mov cx, 18
    call waitkeyframes
    jc esout
    RECT 52, 112, 216, 8, 17
    mov cx, 10
    call waitkeyframes
    jnc esblink
esout:
    call flushkeys
    call fadeout
    ret

; one step of the jump, the height comes from jumptab
; the dino is drawn on top of the old picture, only the strip it left is erased
updatejump:
    cmp word [jumpstep], 0           ; first step: stand up and play the jump sound
    jne ujgo
    mov byte [ducking], 0
    mov ax, 1900
    mov cx, 2
    call beep
ujgo:
    cmp byte [duckkey], 0            ; down arrow in the air = fall faster
    je ujnofall
    cmp word [jumpstep], 9
    jb ujnofall
    cmp word [jumpstep], jumpfall
    jae ujnofall
    mov word [jumpstep], jumpfall          ; skip the floating part
ujnofall:
    mov bx, [jumpstep]
    shl bx, 1
    mov ax, [jumptab+bx]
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
    cmp word [jumpstep], (jumpend-jumptab)/2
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

; sky, ground and the road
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
    mov ax, [dinox]
    mov bx, [dinoy]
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
    add ax, [dinox]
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

;palette
setpal:
    mov word [pal1], seg1
    mov word [pal2], seg2
    mov si, dayclouds
    jmp setpalgo
setnight:
    mov word [pal1], night1
    mov word [pal2], night2
    mov si, nightclouds
setpalgo:
    ;cloud colours: index 8 aur 9
    mov dx, 0x3C8
    mov al, 8
    out dx, al
    mov dx, 0x3C9
    mov cx, 6
palcloud:
    lodsb
    out dx, al
    loop palcloud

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
    jnc bmpnodino
    cmp byte [di], '.'
    je bmpnext
    cmp byte [hitcheck], 0
    je bmpnext
    mov byte [crashed], 1
    jmp bmpnext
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

; moves cloud rows 20-75 left by 1 pixel with MOVSB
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
    mov dx, 56                       ; rows 20 to 75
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

; RANDOM OBSTACLES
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

    call obstacleart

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
    cmp bp, 30
    jg mcvisible
    pop bx
    cmp byte [cacton+bx], 1
    jne mccleared
    mov byte [cacton+bx], 2
    cmp byte [cacttype+bx], 2
    jae mccleared
    call addpoint
mccleared:
    cmp bp, 0
    jle mcremove
    push bx
    jmp mcvisible
mcremove:
    mov byte [cacton+bx], 0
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
    cmp bp, 71
    jg mcfar
    mov byte [cactnear], 1
mcfar:
    cmp byte [crashed], 0
    je mcnohit
    pop bx
    ret
mcnohit:
    pop bx
mcnext:
    inc bx
    cmp bx, 3
    jae mcdone
    jmp mcloop
mcdone:
    ret

obstacleart:
    push bx
    mov si, bx
    shl si, 1
    mov bl, [cacttype+bx]
    xor bh, bh
    shl bx, 1
    mov cx, [cactcols+bx]
    mov [bmpcols], cx
    shl cx, 1
    mov ax, [cactrows+bx]
    mov [bmprows], ax
    mov di, [cactbmp+bx]
    mov dx, [cacty+bx]
    mov ax, [cactx+si]
    pop bx
    ret

redrawobstacles:
    xor bx, bx
.next:
    cmp byte [cacton+bx], 0
    je .skip
    call obstacleart
    push bx
    mov bx, dx
    call drawbmp
    pop bx
.skip:
    inc bx
    cmp bx, 3
    jb .next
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
night1: db 3,5,16,  19,26,46
night2: db 9,12,22,  2,3,9
dayclouds:   db 63,30,40,  63,55,20
nightclouds: db 13,17,34,  22,27,44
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

        db '##.'
        db '#.#'
        db '#.#'
        db '#.#'
        db '##.'   ; 12 = D

        db '###'
        db '#.#'
        db '#.#'
        db '#.#'
        db '#.#'   ; 13 = N

        db '##.'
        db '#.#'
        db '##.'
        db '#.#'
        db '#.#'   ; 14 = R

        db '#.#'
        db '#.#'
        db '#.#'
        db '#.#'
        db '###'   ; 15 = U

        db '###'
        db '#..'
        db '#.#'
        db '#.#'
        db '###'   ; 16 = G

        db '###'
        db '#.#'
        db '###'
        db '#.#'
        db '#.#'   ; 17 = A

        db '#.#'
        db '###'
        db '###'
        db '#.#'
        db '#.#'   ; 18 = M

        db '###'
        db '#..'
        db '##.'
        db '#..'
        db '###'   ; 19 = E

        db '#.#'
        db '#.#'
        db '#.#'
        db '#.#'
        db '.#.'   ; 20 = V

;score text: each number is a font index: 0-9 = digits, 10 = H, 11 = I, 12 = space, 0FFh = end
numbuf:   db 0, 0, 0, 0, 0                       ; 5 digits made by todigits
hifile:   db 'DINOHI.DAT', 0                     ; the high score is kept in this file

titletxt: db 'DINORUSH', 0
overtxt:  db 'GAME OVER', 0
caughttxt: db 'THE PURSUER CAUGHT UP.', 0
quittxt:  db 'RUN ENDED', 0
subtxt:   db 'THE FERN HOLLOW', 0
sleeptxt: db 'THE HOLLOW AT DUSK', 0
riledtxt: db 'WHOA!', 0
runtxt: db 'RUN!', 0
stumbledtxt: db 'YOU STUMBLED!', 0
impacttxt: db 'CAUGHT!', 0
playerone: db 'ZUNAIRA SHAKEEL', 0
rollone: db '25L-0776', 0
playertwo: db 'BEHZAD MIRZA', 0
rolltwo: db '25L-0750', 0
semtxt:   db 'SEMESTER 3 / BCS-3C', 0
briefingtxt: db 'CHASE PAUSED', 0
jumptxt: db 'UP / SPACE  Jump', 0
duckt: db 'DOWN        Duck', 0
othercontrolstxt: db 'ESC Pause  M Music', 0
starttxt: db 'ENTER Resume chase', 0
yourtxt:  db 'CACTI CLEARED: ', 0
exittxt:  db 'Press any key to exit', 0          ; 21 chars
newtxt:   db 'NEW HIGH SCORE', 0
esctxt1:  db 'Are you sure you want to exit the game?', 0
esctxt2:  db 'Y = exit, any other key = resume', 0
pausedtxt: db 'RUN PAUSED', 0
youttxt: db 'Y  End the run', 0
nbacktxt: db 'N  Keep running', 0
anybacktxt: db 'Any other key also resumes.', 0
cheertexts: dw hooraytxt, keepuptxt, nicejumptxt, goodruntxt
hooraytxt:   db 'HOORAY!', 0
keepuptxt:   db 'KEEP IT UP!', 0
nicejumptxt: db 'NICE JUMP!', 0
goodruntxt:  db 'GREAT RUN!', 0

; title screen texts
besttxt:    db 'BEST RUN: ', 0
presstxt:   db 'PRESS ANY KEY', 0
creditstxt: db 'ZUNAIRA + BEHZAD', 0
titleglyphs: db 12, 11, 13, 0, 14, 15, 5, 10, 0xFF   ; D I N O R U S H
overglyphs:  db 16, 17, 18, 19, 0xFE, 0, 20, 19, 14, 0xFF   ; G A M E _ O V E R
quitglyphs:  db 14, 15, 13, 0xFE, 19, 13, 12, 19, 12, 0xFF  ; R U N _ E N D E D
clearedtxt:  db 'CACTI CLEARED', 0
quitsub:     db 'YOU CALLED IT A DAY.', 0

hopheights: db 12, 24, 34, 42, 44
hopturn:    db 38, 28, 16, 8, 0
hopend:

jumptab:  dw 12, 22, 30, 38, 44, 48, 52, 54, 56, 56, 56, 56, 56, 56, 56, 56
jumpfall equ ($-jumptab)/2
          dw 54, 52, 48, 44, 38, 30, 22, 12, 0
jumpend:

%macro NOTE 2
    dw %1
    db %2
%endmacro

melody:
    NOTE 8126, 3
    NOTE 0, 5
    NOTE 12176, 2
    NOTE 0, 2
    NOTE 8126, 2
    NOTE 0, 2
    NOTE 6833, 3
    NOTE 0, 5
    NOTE 6088, 2
    NOTE 0, 2
    NOTE 6833, 2
    NOTE 0, 2
    NOTE 8126, 3
    NOTE 0, 5
    NOTE 9121, 2
    NOTE 0, 2
    NOTE 8126, 2
    NOTE 0, 2
    NOTE 5424, 3
    NOTE 0, 5
    NOTE 6088, 2
    NOTE 0, 6
    NOTE 6833, 3
    NOTE 0, 5
    NOTE 12176, 2
    NOTE 0, 2
    NOTE 6833, 2
    NOTE 0, 2
    NOTE 6088, 3
    NOTE 0, 5
    NOTE 6833, 2
    NOTE 0, 2
    NOTE 6088, 2
    NOTE 0, 2
    NOTE 8126, 3
    NOTE 0, 5
    NOTE 9121, 2
    NOTE 0, 2
    NOTE 12176, 2
    NOTE 0, 2
    NOTE 8126, 4
    NOTE 0, 12
melodyend:

; jingles for the title and end screens (divisor, frames), NOTE 0,0 ends a tune
jingletitle:                         ; rising, "here we go"
    NOTE 4554, 3
    NOTE 3616, 3
    NOTE 3044, 3
    NOTE 2281, 6
    NOTE 0, 2
    NOTE 2281, 3
    NOTE 1810, 8
    NOTE 0, 0
jinglewin:                           ; new high score fanfare
    NOTE 2281, 3
    NOTE 1810, 3
    NOTE 1522, 3
    NOTE 1140, 8
    NOTE 0, 2
    NOTE 1140, 3
    NOTE 1522, 3
    NOTE 1140, 10
    NOTE 0, 0
jinglelose:                          ; caught: sad falling notes
    NOTE 3044, 4
    NOTE 3616, 4
    NOTE 4554, 4
    NOTE 6088, 12
    NOTE 0, 0
jinglequit:                          ; quit: two soft notes
    NOTE 2711, 4
    NOTE 0, 2
    NOTE 3616, 8
    NOTE 0, 0

;game settings: change these to tune the game
roadspeed:  dw 4                     ; road and cacti move this many pixels per frame (keep it even)
cloudrate:  dw 2                     ; clouds move 1 pixel every this many timer ticks (18 ticks a second)
legrate:    dw 4                     ; legs swap every this many frames
framewait:  dw 2                     ; screen refreshes per frame (70/2 = 35 frames a second), bigger = slower
hitcheck:   db 1                     ; 1 = collisions on, 0 = off (for testing)

;game state
cloudtick:  dw 0                     ; timer ticks since clouds last moved
quitreq:    db 0                     ; 1 = the player said Y to the exit question
legtick:    dw 0                     ; frames since legs last swapped
legframe:   db 0                     ; which leg frame is showing: 0 or 1
roadpos:    dw 0                     ; how far the road has moved in total
crashed:    db 0
night:      db 0
scenescore: dw 0
cheerticks: db 0
cheervisible: db 0
cactnear:   db 0                     ; 1 = a cactus is close to the dino this frame
seed:       dw 0                     ; random number seed
nextgap:    dw 400                   ; pixels of road until the next cactus
escflag:    db 0                     ; 1 = ESC was pressed
jumping:    db 0                     ; 1 = dino is in a jump
jumpstep:   dw 0                     ; frame number inside the jump
dinox:      dw 30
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
paused:     db 0
pausebufseg: dw 0
scorechime: db 0
musickey:   db 0
musicmuted: db 0
musicindex: dw 0
musicpitch: dw 0
musicleft:  db 0
facing:     db 0                     ; 1 = the dino looks to the left (story only)
bigx:       dw 0                     ; x of the big dino's head (story only)
bigy:       dw 0
leadleft:   db 0
catchrow:   dw 0
dinopixtab: dw dinopix0, dinopix1, dinopix2, dinopix3, dinopix4

;cacti: up to 3 on screen at once
cacton:     db 0, 0, 0               ; 0 = empty, 1 = ahead, 2 = passed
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

;big buffers: uninitialised, they are not stored in the .COM file
section .bss
palbuf:     resb 768                 ; copy of the 256 palette colours for the fade
savebuf:    resb 5120
dinopix0:   resb 1680                ; dino pixels, running, leg frame 0 (42 x 40)
dinopix1:   resb 1680                ; running, leg frame 1
dinopix2:   resb 1680                ; ducking, leg frame 0
dinopix3:   resb 1680                ; ducking, leg frame 1
dinopix4:   resb 1680                ; facing left, scared
dinoflip:   resb 315                 ; mirrored dino body (21 x 15)
legflip:    resb 105                 ; mirrored legs (21 x 5)
briefbuf:   resb briefWidth*briefHeight