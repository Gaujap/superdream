#pragma once
// Accented letters of the western character set. The English text uses only é, a French text layer the others as well.
#define ACCENTED_LETTERS \
  [0x01] = "À", [0x02] = "Á", [0x03] = "Â", [0x04] = "Ç", [0x05] = "È", [0x06] = "É", [0x07] = "Ê", [0x08] = "Ë", [0x09] = "Ì", \
  [0x0b] = "Î", [0x0c] = "Ï", [0x0d] = "Ò", [0x0e] = "Ó", [0x0f] = "Ô", [0x10] = "Œ", [0x11] = "Ù", [0x12] = "Ú", [0x13] = "Û", \
  [0x14] = "Ñ", [0x15] = "ß", [0x16] = "à", [0x17] = "á", [0x19] = "ç", [0x1a] = "è", [0x1b] = "é", [0x1c] = "ê", [0x1d] = "ë", \
  [0x1e] = "ì", [0x20] = "î", [0x21] = "ï", [0x22] = "ò", [0x23] = "ó", [0x24] = "ô", [0x25] = "œ", [0x26] = "ù", [0x27] = "ú", \
  [0x28] = "û", [0x29] = "ñ", [0x2a] = "º", [0x2b] = "ª", [0x68] = "â", [0x6f] = "í"
// Signs that the French text has in places where the English has none.
static inline const char *westernSign(unsigned b) {
  static const char *const signs[256] = {
      ACCENTED_LETTERS, [0x2d] = "&", [0x2e] = "+", [0x35] = "=", [0x36] = ";", [0x5b] = "%", [0x5c] = "(", [0x5d] = ")",
      [0x77] = " ", [0xab] = "!", [0xac] = "?", [0xad] = ".", [0xae] = "-", [0xaf] = "·", [0xb0] = "…", [0xb1] = "“",
      [0xb2] = "”", [0xb3] = "‘", [0xb4] = "’", [0xb5] = "♂", [0xb6] = "♀", [0xb7] = "₽", [0xb8] = ",", [0xb9] = "×",
      [0xba] = "/", [0xf0] = ":"};
  return b < 256 ? signs[b] : 0;
}
