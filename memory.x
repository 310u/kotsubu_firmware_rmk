MEMORY
{
  /* NOTE 1 K = 1 KiB = 1024 bytes */
  /* These values correspond to the nRF52840 WITH Adafruit nRF52 bootloader */
  /* LENGTH ends at board_config::STORAGE_START_ADDR (0xA0000) so the linker
     fails instead of overwriting the RMK storage region. */
  FLASH : ORIGIN = 0x00001000, LENGTH = 0x9F000
  RAM : ORIGIN = 0x20000008, LENGTH = 255K

  /* These values correspond to the nRF52840 */
  /* FLASH : ORIGIN = 0x00000000, LENGTH = 1024K */
  /* RAM : ORIGIN = 0x20000000, LENGTH = 256K */
}