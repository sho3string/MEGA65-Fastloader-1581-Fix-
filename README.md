# MEGA65 fastloader: real floppy fix

This fix is for the direct-F011 fastloader that many MEGA65 games use: the one based on the MEGA Sisters source (MegaStyle), refactored for KickAssembler by Trap/Bonzai (`Loader.asm` / `fast_loader_kickass.asm`, `LoadFile(addr, "NAME")`).

It was tested on a real MEGA65 (internal 3.5" drive, and D81 images on SD) and in Xemu, in Track & Field, Mikie and Yie Ar Kung Fu.

## Symptom

The game loads fine from a D81 image on the SD card. From a real floppy it stops with `load error!` / `floppy error!`, however the disk was written (BACKUP, M-copy, Floppy/D81 Imager, ...).

## Cause

A D81 track holds 40 blocks of 256 bytes. On the disk these are 20 physical 512-byte sectors, **10 on each side**:

| D81 blocks | Side | Physical sectors |
|---|---|---|
| 0-19 | 0 | 1-10 |
| 20-39 | 1 | 1-10 |

The original `ReadSector` does this:

```
$D084 = track - 1
$D085 = (block >> 1) + 1        ; 1..20
$D086 = 0                       ; always side 0
$D080 = $60                     ; always the same head
```

For a D81 image, the core (mega65-core `sdcardio.vhdl`) works out the image offset as `track*20 + (sector-1) + (10 if $D086 <> 0)`. So asking for sector 11-20 on side 0 still lands on the right bytes. Xemu does the same, so the bug never shows up from SD.

A real disk has no sectors 11-20. The read ends with RNF (`$D082` bit 4), and the loader reports an error.

Two more details matter:

- **The head select bit picks the side.** The MFM decoder only compares track and sector in the sector header, not the side byte, so it's the head select bit (`$D080` bit 3) that decides which side is read. On a 1581-format disk, side 0 is the upper head, selected with bit 3 **set** (`$68`). Side 1 is bit 3 clear (`$60`).
- **Carry is the error flag.** `ReadSector` returns its error in the carry flag, so any new code before the read must leave carry **clear** on success.

## The fix

Replace the start of `ReadSector`, meaning everything before `lda #$41 / sta $d081`, with the code below. `LoadFile`, the DMA code and the rest of the loader stay as they are.

```asm
//$D080 values: motor + LED + head select (put these near the top)
.const FDC_SIDE0 = $68              // 1581 side 0 = upper head (SIDE bit set)
.const FDC_SIDE1 = $60              // 1581 side 1

//x = track (1 to 80), y = block (0 to 39)
ReadSector:
                    //(tracks begin at 0 not 1)
                    dex
                    stx $d084

                    //Convert block
                    tya
                    lsr             //Carry = second half of the 512-byte sector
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

                    //Automatic track seeking on (it is by default)
                    lda #$80
                    sta $d696

                    //Carry must be clear on success (cpy/sbc above can set it)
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
```

The new code is about 14 bytes longer. If your loader sits in a tight area, check your memory guards after assembling.

## Notes

- **D81 images are unaffected.** With this mapping the core and Xemu read exactly the same bytes as before.
- **The `clc` is essential.** Without it, every block on side 1 (blocks 20-39) fails, even from SD.
- **Head stepping is automatic.** `$D696` bit 7 (F011 AUTOTUNE) is on by default and seeks to the requested track on every read. Don't write `$01` there, because that turns it **off**.
- **`$D801` isn't the floppy controller.** The old `lda #$20 / sta $d801` in `ReadSector` writes to colour RAM, so it can be removed.
- **Writes need the same mapping.** Any of your own F011 code that **writes** sectors (high scores, etc.) must use this mapping too. The side byte isn't checked, so a write with the wrong head lands on the other side of the disk and corrupts it.
- **Only drive 0 is read.** The loader always reads F011 drive 0 (device 8), so an image mounted as device 9 still gives a load error.
- **Use a good disk.** Use a freshly formatted floppy. If BACKUP reports an error such as `27,READ ERROR,47,10`, the disk is bad and no loader will read that track.

## Debugging tip

After a failed read, these registers tell you what happened:

| Register | Meaning |
|---|---|
| `$D082` | FDC status: `$10` = sector not found, `$08` = CRC error |
| `$D084`-`$D086` | track, sector and side that were asked for |
| `$D6A3`-`$D6A5` | track, sector and side of the last header the drive saw |

If `$D6A3` matches `$D084`, the head is on the right track and the sector itself wasn't found.

## References

- mega65-core: `src/vhdl/sdcardio.vhdl` (F011 registers, D81 image offset), `src/vhdl/mfm_decoder.vhdl` (sector header matching), `iomap.txt`
- 1581 disk layout (header side 0 on head 1): Greaseweazle diskdefs, `commodore.1581`
