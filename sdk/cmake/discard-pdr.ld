/* Linked into Release builds for the MIPS targets (flags.cmake). Every MIPS
   object carries a .pdr section, procedure descriptors for debuggers that DWARF
   replaced long ago. It is never loaded, and -s keeps it: in a small program it
   is most of the file. INSERT keeps lld's default layout for everything else. */
SECTIONS { /DISCARD/ : { *(.pdr) } }
INSERT AFTER .text;
