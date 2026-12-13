# Setting up a restaurant's menu

Each brand picks **one** way to build its menu, in the restaurant app under **Menu → Menu setup** (Brand HQ only):

| Method | Who it's for | What changes the menu |
|---|---|---|
| **Connect my POS (API)** | Restaurants with a POS (Toast, Square, Clover or similar) | Only the menu API. The app can't edit item details, so the POS stays the one source of truth. Orders are sent into the POS. |
| **Add it myself (manual)** | Restaurants without a POS | Only the restaurant app. The menu API refuses imports. Orders go straight to the kitchen board. |

The database enforces the choice, not just the app: every manual-edit function refuses on an API brand, and every import refuses on a manual brand. Switching is allowed at any time. The current menu is kept and simply becomes editable the other way.

Things every store can still do in either mode: stock / 86, a store-level price, and hiding an item at one store (Menu → tap an item).

## Manual method

Menu → **New item** (or Menu setup → *Add a menu item*). Every item has:

- **Name** (2–60 characters) and **description** (10–300). The description is what customers read; say what's in it.
- **Category** (create one right there with *+ New*), **price**, and optional **calories**.
- **Photo**: JPG, PNG or WebP up to 3 MB. It's shrunk to 1200 px before upload. Without a photo, the picture you choose (burger, fries, drink…) is drawn instead.
- **Label** (optional, up to 20 characters, e.g. "New"). Health or "best" claims are refused.
- **Allergens**: the 9 major allergens (Dairy, Egg, Gluten, Soy, Sesame, Peanut, Tree nut, Fish, Shellfish). Customers filter the menu by these, so tick every one that applies.
- **Diet marks**: Vegetarian, Vegan (also counts as vegetarian), Contains chicken.
- **Spice** (None to Hot) and **prep effort** (used for kitchen timing).
- **Options**: groups like "Size" (pick one, required) or "Extras" (pick several, up to N), each option with an optional extra price and a default.

Categories can be renamed, reordered and deleted (only when empty) from Menu setup. Removing an item that was ever ordered archives it (restore it from *Removed items*); otherwise it's deleted, photo included.

## API method

1. Menu setup → **Create API key**. The key starts with `pipmenu_` and is shown once only; only a hash is stored. Revoke and recreate it if it leaks. A brand can have up to 5 active keys.
2. Your POS (or developer) sends the menu with an HTTP POST:

```
POST https://mjuxzellwtompiojnhph.supabase.co/rest/v1/rpc/menu_api_import
apikey: <the app's publishable key>
Content-Type: application/json

{ "p_api_key": "pipmenu_…", "p_menu": { …menu… } }
```

### The menu body

```json
{
  "mode": "full",
  "categories": [{ "id": "burgers", "name": "Burgers", "sort": 1 }],
  "option_groups": [
    { "id": "size", "name": "Size", "min": 1, "max": 1,
      "options": [{ "id": "single", "name": "Single", "price_cents": 0, "default": true },
                  { "id": "double", "name": "Double", "price_cents": 250 }] }
  ],
  "items": [
    { "id": "BRG-001", "name": "Smash Burger", "category": "burgers",
      "description": "Two smashed patties, American cheese, pickles and Pip sauce.",
      "price_cents": 899, "calories": 760, "allergens": ["Dairy", "Gluten", "Sesame"],
      "diet": [], "spice": 0, "prep": 2, "tag": "Fan favorite",
      "image_url": "https://your-cdn.example/smash.jpg", "art": "burger",
      "option_groups": ["size"], "available": true }
  ]
}
```

- `mode`: `full` replaces the menu (items and categories you don't send are taken off it); `partial` only adds or updates what you send.
- `id`s are your POS codes (1–64 letters, numbers or `. _ : -`). The item `id` becomes the item's POS code, so orders map back to your POS automatically.
- Optional item fields: `description`, `calories`, `allergens`, `diet` (`v`, `vg`, `ch`), `spice` (0–3), `prep` (1–5), `tag`, `image_url` (https), `art` (`burger`, `fries`, `chicken`, `drink`, `salad`, `bowl`, `plate`), `option_groups`, `available`.
- The whole import is checked first. If anything is wrong, **nothing changes** and the reply lists every problem (up to 50), e.g. `items[3]: unknown allergen "Glitter"`.
- A successful reply: `{"ok": true, "mode": "FULL", "categories": 4, "option_groups": 3, "items_created": 2, "items_updated": 18, "items_removed": 1}`.
- Limits: 30 imports per key per hour, 1 MB per import, 500 items, 50 categories, 100 option groups.

Every import, accepted or rejected, appears under *Recent imports* in Menu setup.
