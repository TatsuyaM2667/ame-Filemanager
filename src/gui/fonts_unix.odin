#+build linux, freebsd, openbsd, netbsd
package main

// Known paths first (no fontconfig startup cost); fc-match is the fallback.
UI_FONTS :: []string {
	"/usr/share/fonts/Adwaita/AdwaitaSans-Regular.ttf",
	"/usr/share/fonts/adwaita-sans-fonts/AdwaitaSans-Regular.ttf",
	"/usr/share/fonts/cantarell/Cantarell-VF.otf",
	"/usr/share/fonts/noto/NotoSans-Regular.ttf",
	"/usr/share/fonts/TTF/DejaVuSans.ttf",
	"/usr/share/fonts/dejavu/DejaVuSans.ttf",
	"/usr/local/share/fonts/adwaita/AdwaitaSans-Regular.ttf",
	"/usr/local/share/fonts/noto/NotoSans-Regular.ttf",
	"/usr/local/share/fonts/dejavu/DejaVuSans.ttf",
	// Debian / Ubuntu
	"/usr/share/fonts/opentype/cantarell/Cantarell-VF.otf",
	"/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
	// Fedora
	"/usr/share/fonts/google-noto/NotoSans-Regular.ttf",
	"/usr/share/fonts/google-noto-vf/NotoSans[wght].ttf",
	"/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf",
	// openSUSE
	"/usr/share/fonts/truetype/DejaVuSans.ttf",
}
CJK_FONTS :: []string {
	"/usr/share/fonts/noto/NotoSansCJKjp-Regular.otf",
	"/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
	"/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
	"/usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc",
	"/usr/local/share/fonts/noto/NotoSansCJK-Regular.ttc",
	"/usr/local/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
	"/usr/share/fonts/google-noto-sans-cjk-vf-fonts/NotoSansCJK-VF.ttc", // Fedora
	"/usr/share/fonts/google-noto-sans-cjk-fonts/NotoSansCJK-Regular.ttc",
	"/usr/share/fonts/truetype/fonts-japanese-gothic.ttf", // Debian / Ubuntu: whatever Japanese font is installed
	"/usr/share/fonts/opentype/ipafont-gothic/ipag.ttf",
	"/usr/share/fonts/truetype/vlgothic/VL-Gothic-Regular.ttf",
}
CJK_BOLD_FONTS :: []string {
	"/usr/share/fonts/noto/NotoSansCJKjp-Bold.otf",
	"/usr/share/fonts/noto-cjk/NotoSansCJK-Bold.ttc",
	"/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc",
}
ICON_FONTS :: []string {
	"/usr/share/fonts/nerd-symbols-only/SymbolsNerdFont-Regular.ttf",
	"/usr/share/fonts/TTF/SymbolsNerdFont-Regular.ttf",
	"/usr/share/fonts/nerd-fonts/SymbolsNerdFont-Regular.ttf",
	"/usr/share/fonts/TTF/SymbolsNerdFontMono-Regular.ttf",
	"/usr/local/share/fonts/nerd-fonts-symbols/SymbolsNerdFont-Regular.ttf",
	"/usr/share/fonts/truetype/nerd-fonts/SymbolsNerdFont-Regular.ttf",
	"/usr/share/fonts/truetype/SymbolsNerdFont-Regular.ttf",
}

// Where people put a downloaded Symbols Nerd Font when their distribution has no package.
USER_ICON_FONTS :: []string {
	".local/share/fonts/SymbolsNerdFont-Regular.ttf",
	".local/share/fonts/NerdFontsSymbolsOnly/SymbolsNerdFont-Regular.ttf",
	".local/share/fonts/NerdFonts/SymbolsNerdFont-Regular.ttf",
	".fonts/SymbolsNerdFont-Regular.ttf",
}
MONO_FONTS :: []string {
	"/usr/share/fonts/TTF/DejaVuSansMono.ttf",
	"/usr/share/fonts/dejavu/DejaVuSansMono.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
	"/usr/share/fonts/noto/NotoSansMono-Regular.ttf",
	"/usr/local/share/fonts/dejavu/DejaVuSansMono.ttf",
}
