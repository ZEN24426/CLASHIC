import { uiMaterial } from '@kit.ArkUI';

// Semantic color resources (auto-switch with system light/dark mode)
export const CLASHIC_CANVAS: Resource = $r('app.color.clashic_canvas');
export const CLASHIC_CARD: Resource = $r('app.color.clashic_card');
export const CLASHIC_CARD_SOLID: Resource = $r('app.color.clashic_card_solid');
export const CLASHIC_SURFACE_BORDER: Resource = $r('app.color.clashic_surface_border');
export const CLASHIC_TEXT: Resource = $r('app.color.clashic_text');
export const CLASHIC_SECONDARY: Resource = $r('app.color.clashic_secondary');
export const CLASHIC_MUTED: Resource = $r('app.color.clashic_muted');
export const CLASHIC_LINE: Resource = $r('app.color.clashic_line');
export const CLASHIC_BRAND: Resource = $r('app.color.clashic_brand');
export const CLASHIC_BRAND_ON: Resource = $r('app.color.clashic_brand_on');
export const CLASHIC_TINT: Resource = $r('app.color.clashic_tint');
export const CLASHIC_LIGHT_GLOW: Resource = $r('app.color.clashic_light_glow');
export const CLASHIC_AMBIENT_ORB_A: Resource = $r('app.color.clashic_ambient_orb_a');
export const CLASHIC_AMBIENT_ORB_B: Resource = $r('app.color.clashic_ambient_orb_b');
export const CLASHIC_SHADOW: Resource = $r('app.color.clashic_shadow');
export const CLASHIC_HERO_BORDER: Resource = $r('app.color.clashic_hero_border');

// Concentric rounded-corner design tokens (outer = inner + padding)
export const CLASHIC_RADIUS_HERO: number = 28;
export const CLASHIC_RADIUS_CARD: number = 24;
export const CLASHIC_RADIUS_INNER: number = 14;
export const CLASHIC_RADIUS_ICON: number = 12;
export const CLASHIC_RADIUS_ICON_SM: number = 10;
export const CLASHIC_RADIUS_CONTROL: number = 14;
export const CLASHIC_RADIUS_SIDEBAR: number = 26;

// Spacing tokens
export const CLASHIC_SPACE_GAP: number = 14;
export const CLASHIC_SPACE_CARD: number = 16;

// Breakpoint & safe-area keys stored in AppStorage (vp)
export const CLASHIC_BP_KEY: string = 'clashicBreakpoint';
export const CLASHIC_TOP_INSET_KEY: string = 'clashicTopInset';
export const CLASHIC_BOTTOM_INSET_KEY: string = 'clashicBottomInset';
export type ClashicBreakpoint = 'sm' | 'md' | 'lg';

export function resolveBreakpoint(widthVp: number): ClashicBreakpoint {
  if (widthVp >= 840) {
    return 'lg';
  }
  if (widthVp >= 600) {
    return 'md';
  }
  return 'sm';
}

// HarmonyOS 7 (API 26) global immersive light & sensory material factories
export function createFloatingBarMaterial(): uiMaterial.ImmersiveMaterial {
  return new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    applyShadow: true,
    interactive: true,
    lightEffect: { color: CLASHIC_LIGHT_GLOW }
  });
}

export function createSidebarMaterial(): uiMaterial.ImmersiveMaterial {
  return new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.REGULAR,
    applyShadow: false,
    interactive: true,
    lightEffect: { color: CLASHIC_LIGHT_GLOW }
  });
}

export function createCardMaterial(): uiMaterial.ImmersiveMaterial {
  return new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.REGULAR,
    applyShadow: false,
    interactive: true,
    lightEffect: { color: CLASHIC_LIGHT_GLOW }
  });
}

export function createHeroMaterial(): uiMaterial.ImmersiveMaterial {
  return new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THICK,
    materialColor: '#D90C3E4A',
    applyShadow: true,
    interactive: true,
    lightEffect: { color: '#7087DDE7' }
  });
}