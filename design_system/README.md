# Pip's brand book

Pip's is a working name. Swap in the client's brand name and logo; no logo exists yet, so set the name in the display face.

**Promise:** your order, fast and friendly.
**Personality:** upbeat, quick, helpful, a little cheeky. Never pushy.
**Product:** a quick-service ordering app for the US market, on iOS and Android, with a tablet app for the kitchen.

## Content fundamentals
- American English, short lines: "Hey! Want your usual smash burger?"
- Pip says one thing at a time, under 70 characters.
- The kitchen screen has no mascot chatter: items, order numbers and timers only.
- Prices in USD, "plus tax" at checkout. Show calories beside each price (US chains with 20 or more locations must).

## Visual foundations
- Premium but hungry look: warm cream ground, white cards, espresso text, generous space, soft shadows. Warm colors make food look good; magenta stays the one strong brand color (about 10% of a screen).
- `magenta` is for action: Add, Checkout and Pip, with `on-magenta` text. Use `accent` for magenta text and icons.
- `plum` is now espresso brown: it carries offers and the bag bar, with `on-plum` text. `blush` is warm peach and sits behind food and Pip.
- `gold` marks deals, badges and progress, with `on-gold` text. `chili` is for hot and popular tags and the spice meter, with `on-chili` text; keep it small because red also means error. `success` green is for fresh, ready and Good fit.
- Display face Baloo 2, text face Nunito Sans. Rounded cards (`radius-lg`) and pill buttons.

## Food symbols
- Small icons beside each item name, 15 to 18px: V in a green circle = vegetarian, leaf = vegan, drumstick = chicken, one to three chilis = mild, medium or hot.
- Never rely on color alone: every icon has a text label for screen readers, and the customize sheet spells them out. A legend sits under the menu.
- Use `Pip.diet(kind)`, `Pip.spice(level)`, `Pip.marks(item)` and `Pip.legend()` from the components bundle. Restaurants set them per item in the Menu tab.
- US note: there is no national veg mark, so these are plain-language symbols. Allergen warnings are separate and always shown as text.

## Ordering actions
- Every food card has an image, calories, price and a full-width Add button that becomes a quantity stepper.
- Offers state the real saving. The free-fries bar shows true progress. No fake countdowns or false scarcity.
- Sort by recommended, price or calories. Filter by picture category.

## Mascot
Pip is a talking takeout bag.

| Moment | Mood | Example line |
|---|---|---|
| App opens | happy | Hey! Want your usual smash burger? |
| Item added | excited | Nice pick! Fries with that? |
| Order placed | cooking | Kitchen's on it. About 12 minutes. |
| Delay or empty cart | sorry | Your bag's empty. Add something tasty! |

Voice is off until the customer taps the speaker. The text always shows.

## iOS and Android
- One design, small platform differences: iOS has the Dynamic Island and home indicator; Android has the camera punch-hole and a Material-style navigation pill.
- Touch targets are at least 48px.
- Kitchen app runs on iPad or Android tablets.

## Imagery and iconography
Food images are illustrations drawn in code, standing in until the client supplies photos. Line icons, 2px stroke.