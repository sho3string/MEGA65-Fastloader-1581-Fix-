//
// Refactored fastloader based on code from MEGASISTERS sourcecode.
// This one works with the KickAss assembler.
//
// Include this file in your project, #import "fast_loader_kickass.asm"
// Then you can use the LoadFile(destination,filename) macro: 
// Example: LoadFile($10000, "MYFILE")
// 
// Original code by MegaStyle. Refactored by Trap/Bonzai.
//
// 2022.01.17 * Trap * Initial version 
// 2026.12.21 * Muse * Fix 1581 compatibility

// ----------------------------------------------------------------------------


//Location of loader buffer
.const FILE_BUFFER = $0200

//$D080 values: motor + LED + head select. On a 1581 disk side 0 is the upper head
//(SIDE bit set). If a real disk ever reads the wrong side, swap these two.
.const FDC_SIDE0 = $68              // motor + LED + head for 1581 side 0
.const FDC_SIDE1 = $60              // motor + LED + head for 1581 side 1

* = * "Loader routine - Loader.asm"

// ----------------------------------------------------------------------------

.macro LoadFile(addr, fname) {
                    lda #>FLOPPYIO.ZPBase
                    tab // set new zp base
                    bra !+
FileName:
                    .text fname
                    .byte $00
!:
                    lda #addr >> 20
                    sta FLOPPYIO.MBank+1
                    lda #<addr
                    ldx #>addr
                    ldy #( addr & $f0000 ) >> 16
                    jsr FLOPPYIO.SetLoadAddress
                    ldx #<FileName
                    ldy #>FileName
                    jsr FLOPPYIO.LoadFile
                    bcc LoadOK
error:             jmp FLOPPYIO.Error
LoadOK:            tba // restore zp base
// ki-bo: This does not restore the base page to its original value. You may want to consider something like
//
// lda RestoreBP:#$00
// tab
//
//
// and store BP at the beginning with
//
// tba
// sta RestoreBP

}

// ----------------------------------------------------------------------------
// LoaderDiag: LoaderDiagCode() - place it once, with that label, anywhere in the boot code (it is only reached on a load error, so it may
// sit where the game later puts data). After "load error!" it shows, in hex: FDC status ($D082), the
// track, sector and side asked for ($D084-$D086), and the track, sector and side of the last sector
// header the drive saw ($D6A3-$D6A5), then flashes the border for ever.
.macro LoaderDiagCode() {
                    ldx #11
                    lda $d082
                    jsr ErrHex
                    lda $d084
                    jsr ErrHex
                    lda $d085
                    jsr ErrHex
                    lda $d086
                    jsr ErrHex
                    lda $d6a3
                    jsr ErrHex
                    lda $d6a4
                    jsr ErrHex
                    lda $d6a5
                    jsr ErrHex
ErrLoop:            inc $d020
                    bra ErrLoop
ErrHex:             pha
                    lda #$20            // space
                    sta $0800,x
                    inx
                    pla
                    pha
                    lsr
                    lsr
                    lsr
                    lsr
                    jsr ErrNyb
                    pla
                    and #$0f
                    jmp ErrNyb
ErrNyb:             cmp #10
                    bcc !+
                    sbc #9              // screen codes 1-6 = a-f
                    bra !++
!:                  ora #$30            // screen codes $30-$39 = 0-9
!:                  sta $0800,x
                    inx
                    rts
}

// ----------------------------------------------------------------------------

.namespace FLOPPYIO {

.align $100
// ki-bo: You could use an alignment with a smaller power of two ($10), since this is just to prevent the data
// from crossing a page boundary. This may help keeping number of unused bytes low.
ZPBase:
// ki-bo: Use .zp directive of kickass to mark this section. The assembler will then automatically address them
// with their low-byte only.
FileNamePtr:		.word $0000
BufferPtr:			.word $0000
NextTrack:			.byte $00
NextSector:		.byte $00
PotentialTrack:	.byte $00
PotentialSector:	.byte $00
SectorHalf:		.byte $00

// -----------------

                    // Error during loading: "load error!" and the FDC registers (LoaderDiag below)
Error:              ldx #0
showerr:            lda errortext,x
                    sta $0800,x
                    inx 
                    cpx #11
                    bne showerr
                    jmp LoaderDiag
errortext:          .text "load error!"

// -----------------

SetLoadAddress:   sta DMACopyToDest + 0
                    stx DMACopyToDest + 1
                    sty Ory+1
                    lda DMACopyToDest + 2
                    and #$f0
Ory:               ora #$ef
                   sta DMACopyToDest + 2
MBank:             lda #$ef
                   sta DMACopyToDestination + 4
                   rts

// -----------------

LoadFile:           stx FileNamePtr
                    sty FileNamePtr+1

                    //First get directory listing track/sector
                    ldx #40
                    ldy #0
                    jsr ReadSector
                    bcs FileNotFoundError

                    //Read first directory
                    jsr CopyToBuffer
                    ldx FILE_BUFFER       //track, first byte of directory entry
                    ldy FILE_BUFFER + 1   //sector, second byte of directory entry

NextDirectoryPage:  jsr FetchNext
                    jsr CopyToBuffer

                    //Get first entry  pointer to next track/sector
                    ldy #$00
                    ldx #$00 //Store For beginning of entry
LoopEntry:          lda (BufferPtr), y
                    beq !+  //Dont store next track if 0
                    sta NextTrack
!:                  iny
                    lda (BufferPtr), y
                    beq !+ //Dont store next sector if 0
                    sta NextSector
!:                  iny

                    //FileType
                    lda (BufferPtr), y
                    iny

                    //Get this entries track/sector info
                    lda (BufferPtr), y
                    beq FileNotFoundError //Track 00 implies no file here
                    sta PotentialTrack
                    iny

                    lda (BufferPtr), y
                    sta PotentialSector
                    iny

                    ldz #$00
FilenameLoop:      
					lda (BufferPtr), y
                    cmp #$a0
                    beq FileFound
                    cmp (FileNamePtr), z
                    bne NextEntry
                    iny
                    inz
                    cpz #$10
                    bne FilenameLoop

FileFound:         txa
                    clc
                    adc #$1e
                    tay

                    //If a match set track/sector
                    lda PotentialTrack
                    sta NextTrack
                    lda PotentialSector
                    sta NextSector
                    bra FetchFile

NextEntry:          //advance $20 bytes to next entry
                    txa
                    clc
                    adc #$20
                    tax
                    tay
                    bcc LoopEntry

                    //If crossing page is it still in the sector buffer?
                    jsr AdvanceSectorPtr //Returns 0 if we need to fetch next sector buffer
                    bne LoopEntry

                    //Otherwise we need to fetch new sector buffer
                    ldx <NextTrack
                    ldy <NextSector
                    bra NextDirectoryPage

FileNotFoundError:  //Fall through into Floppy error below

FloppyError:
					//jsr sid , from sid test.
					// Return with carry SET so LoadFile jumps to FLOPPYIO.Error
					// (flashing border + "load error!") instead of silently
					// carrying on with an empty / stale buffer.
					lda #$00
                    sta $d080
                    sec
                    rts

FloppyExit:         
					lda #$00
                    sta $d080
                    clc				// success
                    rts

FetchFile:
LoopFetchNext:      
					ldx NextTrack
                    ldy NextSector
                    jsr FetchNext
                    jsr CopyToBuffer

LoopFileRead:      
					ldy #$00
                    lda (BufferPtr), y
                    sta NextTrack
                    tax
                    iny
                    lda (BufferPtr), y
                    sta NextSector
                    taz
                    dez
                    iny
                    lda #$fe
                    cpx #$00
                    bne !+
                    tza
!:                  sta DMACopyToDestLength
                    jsr CopyFileToPosition
                    lda NextTrack
                    beq done

                    //Increase dest
                    clc
                    lda DMACopyToDest + 0
                    adc #$fe
                    sta DMACopyToDest + 0
                    bcc !+
                    inc DMACopyToDest + 1
                    bne !+
                    inc DMACopyToDest + 2
!:                  jsr AdvanceSectorPtr
                    bne LoopFileRead

                    //Otherwise we need to fetch new sector buffer
                    bra LoopFetchNext

done:               bra FloppyExit

CopyFileToPosition: 
					lda #$02
					clc
					adc SectorHalf
					sta DMACopyToDestSource + 1

					// Execute DMA job
					lda #$00
					sta $d702
					sta $d704
					lda #>DMACopyToDestination
					sta $d701
					lda #<DMACopyToDestination
					sta $d705
					rts

//Returns 0 if we need to fetch next sector buffer
AdvanceSectorPtr: 
					inc BufferPtr + 1
                    lda SectorHalf
                    eor #$01
                    sta SectorHalf
                    rts

//reads next sector, sets carry if an error occurs
FetchNext:          
					jsr ReadSector
                    bcc !+

                    // abort if the sector read failed
                    pla
                    pla //break out of the parent method
!:                  rts

//x = track (1 to 80), y = sector (0 to 39)
//
// A D81 track holds 40 logical 256-byte sectors = 20 physical 512-byte
// sectors, 10 on each side of the disk. Logical sectors 0-19 are on side 0
// (physical sectors 1-10), logical 20-39 on side 1 (physical sectors 1-10).
// On a 1581 disk, side 0 is the drive's upper head (head 1), selected by
// setting the SIDE bit ($D080 bit 3).
// Disk images compute the same offset from $D085/$D086, so both paths work.
// (FDC_SIDE0 / FDC_SIDE1 are at the top of this file)
ReadSector:
                    //(tracks begin at 0 not 1)
                    dex
                    stx $d084

                    //Convert sector
                    tya
                    lsr             //Carry indicates we need second half of sector
                    tay             //Y = physical sector on track, 0..19
                    lda #$00
                    rol
                    sta SectorHalf

                    //Pick the side: 0..9 on side 0, 10..19 on side 1
                    ldx #FDC_SIDE0
                    lda #$00
                    cpy #10
                    bcc !+
                    tya
                    sbc #10         //carry is set here
                    tay
                    ldx #FDC_SIDE1
                    lda #$01
!:                  sta $d086       //side number in the sector header
                    stx $d080       //motor, LED and head select

                    //(sectors begin at 1, not 0)
                    iny
                    sty $d085

                    //Make sure automatic track seeking is on (it is by default)
                    lda #$80
                    sta $d696

                    //Carry must be clear on success (cpy/sbc above can leave it set)
                    clc

                    // Read sector
                    lda #$41
                    sta $d081

                    //WaitForBusy
!:                  lda $d082
                    bmi !-

                    //Check for read error
                    lda $d082
                    and #$18
                    beq !+

                    // abort if the sector read failed
                    sec
!:                  rts

CopyToBuffer:       jsr CopySector
                    ldx #<FILE_BUFFER
                    stx BufferPtr + 0
                    lda #>FILE_BUFFER
                    adc SectorHalf
                    sta BufferPtr + 1
                    rts

CopySector:         //Set pointer to buffer
                    //Select FDC buffer
                    lda #$80
                    trb $d689

                    // Execute DMA job
                    lda #$00
                    sta $d702
                    sta $d704
                    lda #>DMACopyBuffer
                    sta $d701
                    lda #<DMACopyBuffer
                    sta $d705
                    rts

                      //DMA Job to copy from buffer at $200-$3FF to destination
DMACopyToDestination: .byte $0A  // Request format is F018A
                      .byte $80,$00 // Source is $00
                      .byte $81,$00 // Destination is $00
                      .byte $00  // No more options
                      // F018A DMA list
                      .byte 0 // copy + last request in chain
DMACopyToDestLength:  .word $00fe // size of copy
DMACopyToDestSource:  .word FILE_BUFFER + 2 // starting at
                      .byte $00   // of bank
DMACopyToDest:        .word $0800 // destination addr
                      .byte $00   // of bank
                      // !word $0000 // modulo (unused)

                      //DMA Job to copy 512 bytes from sector buffer
                      //at $FFD6C00 to temp buffer at $200-$3ff
DMACopyBuffer:        .byte $0A  // Request format is F018A
                      .byte $80,$FF // Source MB is $FFxxxxx
                      .byte $81,$00 // Destination MB is $00xxxxx
                      .byte $00  // No more options
                      //F018A DMA list
                      .byte 0  // copy + last request in chain
                      .word $0200 // size of copy
                      .word $6C00 // starting at
                      .byte $0D   // of bank
                      .word FILE_BUFFER // destination addr
                      .byte $00   // of bank
                      // !word $0000 // modulo (unused)

}
