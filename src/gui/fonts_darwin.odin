package main

// macOS's own fonts (no fontconfig there). Symbols Nerd Font: Homebrew's
// font-symbols-only-nerd-font cask puts it in ~/Library/Fonts.
UI_FONTS :: []string {
	"/System/Library/Fonts/SFNS.ttf",
	"/System/Library/Fonts/Helvetica.ttc",
	"/System/Library/Fonts/Supplemental/Arial.ttf",
}
CJK_FONTS :: []string {
	"/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc",
	"/System/Library/Fonts/Hiragino Sans GB.ttc",
	"/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
}
CJK_BOLD_FONTS :: []string {
	"/System/Library/Fonts/ヒラギノ角ゴシック W6.ttc",
}
ICON_FONTS :: []string {
	"/Library/Fonts/SymbolsNerdFont-Regular.ttf",
	"/opt/homebrew/share/fonts/SymbolsNerdFont-Regular.ttf",
}
USER_ICON_FONTS :: []string {
	"Library/Fonts/SymbolsNerdFont-Regular.ttf",
	"Library/Fonts/SymbolsNerdFontMono-Regular.ttf",
}
MONO_FONTS :: []string {
	"/System/Library/Fonts/SFNSMono.ttf",
	"/System/Library/Fonts/Menlo.ttc",
	"/System/Library/Fonts/Monaco.ttf",
}
