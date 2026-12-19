-- PCD app content as editable data (PCD Kitchen → App content): the home reel, the restaurant list,
-- The Edit's dishes and app wording. Images are "asset:<file>" (bundled) or https addresses
-- (uploads land in the brand-assets bucket). An entry with "hidden": true is kept but not shown.
insert into brand_app_config (brand_id, section, data) values
('b0000000-0000-4000-8000-000000000003', 'content', '{
  "slides": [
    {"name": "Prime29 Steakhouse", "video": "asset:c5c3babbc6acec562ece7aa0e70b81d3.mp4", "poster": "asset:186479e8248588de3d15e9e901d2bb60.jpg", "label": "Steak on the grill and plated at Prime29 Steakhouse"},
    {"name": "Sexy Steak", "video": "asset:7944209eb07f507df7e70157ab1f11ed.mp4", "poster": "asset:f3795045bdeb399d295716a545f182bb.jpg", "label": "Australian Wagyu tomahawk at Sexy Steak"},
    {"name": "Aurora Italiana", "video": "asset:9aa9a8f470a607b277c26826af546a6d.mp4", "poster": "asset:933e676a479fa2e6103929e0c44c12e1.jpg", "label": "The kitchen and menu at Aurora Italiana"},
    {"name": "Nara Sushi & Hibachi Steakhouse", "video": "", "poster": "asset:20b4ab352a81b481da92f36b076de720.jpg", "label": "Hibachi fire show at Nara Sushi & Hibachi Steakhouse"}
  ],
  "restaurants": [
    {"name": "Prime29 Steakhouse", "img": "asset:a98002abc58296f0d56bc7322bb8130d.jpg", "type": "Steakhouse", "cat": "Steak", "store_id": "e0000000-0000-4000-8000-000000000001", "venue_key": "prime"},
    {"name": "Sexy Steak", "img": "asset:a5b3559bd26450320208e3f7f29cdbe4.jpg", "type": "Steakhouse", "cat": "Steak", "store_id": "e0000000-0000-4000-8000-000000000002", "venue_key": "sexy"},
    {"name": "Aurora Italiana", "img": "asset:0491a7726b0d5e638f9b1dc91a596de0.jpg", "type": "Italian", "cat": "Italian", "store_id": "e0000000-0000-4000-8000-000000000003", "venue_key": "aurorawb"},
    {"name": "Aurora Italiana · Commerce", "img": "asset:0491a7726b0d5e638f9b1dc91a596de0.jpg", "type": "Italian · Union Lake", "cat": "Italian", "store_id": "e0000000-0000-4000-8000-000000000004", "venue_key": "auroralake"},
    {"name": "Nara Sushi & Hibachi Steakhouse", "img": "asset:2b964ef3dd0a63b87f35569d9e1bdc8a.jpg", "type": "Sushi & Hibachi", "cat": "Sushi", "store_id": "e0000000-0000-4000-8000-000000000005", "venue_key": "nara"},
    {"name": "Stoli’s Tavern", "img": "asset:a22ecaa9f54868b5089ab213f27e8f82.jpg", "type": "Tavern", "cat": "Bar", "store_id": "e0000000-0000-4000-8000-000000000006", "venue_key": "stolis"},
    {"name": "The Boat House", "img": "asset:9cf595b56189e9070b6e17b4bb0b4078.jpg", "type": "Kitchen & Bar · Walled Lake", "cat": "Bar", "soon": true}
  ],
  "edit_dishes": [
    {"id": "wt", "name": "White Tiger Roll", "price": 19, "img": "asset:9af97208342e4456c51bf7463a547ab4.jpg", "cal": 480, "p": "22g", "f": "14g", "c": "64g", "from": "Nara Sushi & Hibachi"},
    {"id": "ck", "name": "Chicken Katsu", "price": 26, "img": "asset:c76c0bc7a770d6143def6f03edaf2a26.jpg", "cal": 820, "p": "42g", "f": "34g", "c": "86g", "from": "Nara Sushi & Hibachi"},
    {"id": "sh", "name": "Spring Hand Roll", "price": 9, "img": "asset:96c649b16797baeac252fca84ff5a6f1.jpg", "cal": 260, "p": "14g", "f": "8g", "c": "32g", "from": "Nara Sushi & Hibachi"},
    {"id": "tt", "name": "Steak Tartare", "price": 25, "img": "asset:cbc5ad7ee139d7ccb47f68ea8324e5a1.jpg", "from": "Sexy Steak", "prime": true},
    {"id": "fm", "name": "Fritto Misto", "price": 22, "img": "asset:1329521208d3693eeb7fdc0ee282de00.jpg", "from": "Aurora Italiana", "prime": true},
    {"id": "mb", "name": "Meatball Siciliano", "price": 23, "img": "asset:8c3bdf7158497eb22e8b01dc2adf62b1.jpg", "from": "Aurora Italiana", "prime": true},
    {"id": "ts", "name": "Spinach Dip", "price": 14, "img": "asset:a22ecaa9f54868b5089ab213f27e8f82.jpg", "from": "Stoli’s Tavern", "prime": true},
    {"id": "lc", "name": "Chocolate Lava Cake", "price": 14, "img": "asset:8d78bad7b7e80ac935fd5c3cac3f5d25.jpg", "from": "Prime29 Steakhouse", "prime": true}
  ],
  "strings": {
    "home_greeting": "Good {part}, {first}.",
    "nav_home": "Home", "nav_reserve": "Reserve", "nav_order": "Order", "nav_edit": "The Edit", "nav_cut": "The Cut",
    "membership_name": "The Cut",
    "concierge_name": "Prima",
    "checkout_note": "Payment is handled by Toast. Your order goes to the kitchen once Toast confirms it."
  }
}'::jsonb)
on conflict (brand_id, section) do nothing;
