package com.clashic.android.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp

data class ClashicPalette(
    val canvas: Color,
    val card: Color,
    val cardStrong: Color,
    val stroke: Color,
    val brand: Color,
    val brandSoft: Color,
    val brandText: Color,
    val ink: Color,
    val inkSub: Color,
    val inkMuted: Color,
    val heroStart: Color,
    val heroEnd: Color,
    val ok: Color,
    val okBg: Color,
    val warn: Color,
    val warnBg: Color,
    val err: Color,
    val errBg: Color,
    val idle: Color
)

object ClashicRadii {
    val Hero = 28.dp
    val Card = 24.dp
    val Inner = 14.dp
    val Chip = 12.dp
    val Bar = 26.dp
}

private val LightPalette = ClashicPalette(
    canvas = Color(0xFFEEF3F6),
    card = Color(0xCCF7FAFC),
    cardStrong = Color(0xEBF7FAFC),
    stroke = Color(0x200F172A),
    brand = Color(0xFF006A78),
    brandSoft = Color(0x1F006A78),
    brandText = Color(0xFFFFFFFF),
    ink = Color(0xFF0E1B24),
    inkSub = Color(0xFF475B69),
    inkMuted = Color(0xFF6B7E8C),
    heroStart = Color(0xFF006A78),
    heroEnd = Color(0xFF0C8A8E),
    ok = Color(0xFF15803D),
    okBg = Color(0x1F15803D),
    warn = Color(0xFFB45309),
    warnBg = Color(0x1FB45309),
    err = Color(0xFFB91C1C),
    errBg = Color(0x1FB91C1C),
    idle = Color(0xFF64748B)
)

private val DarkPalette = ClashicPalette(
    canvas = Color(0xFF091116),
    card = Color(0xA6131F27),
    cardStrong = Color(0xCC16232C),
    stroke = Color(0x24FFFFFF),
    brand = Color(0xFF7FDCE7),
    brandSoft = Color(0x297FDCE7),
    brandText = Color(0xFF062026),
    ink = Color(0xFFEBF4F7),
    inkSub = Color(0xFFA9BDC8),
    inkMuted = Color(0xFF7F96A3),
    heroStart = Color(0xFF0D4E59),
    heroEnd = Color(0xFF0E6B71),
    ok = Color(0xFF4ADE80),
    okBg = Color(0x264ADE80),
    warn = Color(0xFFFBBF24),
    warnBg = Color(0x26FBBF24),
    err = Color(0xFFF87171),
    errBg = Color(0x26F87171),
    idle = Color(0xFF94A3B8)
)

val LocalClashicPalette = staticCompositionLocalOf { LightPalette }

@Composable
fun ClashicTheme(dark: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    CompositionLocalProvider(LocalClashicPalette provides if (dark) DarkPalette else LightPalette) {
        content()
    }
}
