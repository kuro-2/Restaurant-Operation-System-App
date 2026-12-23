// Built-in copy of the PCD settings (what the database had when the app was built), shown until the
// first refresh and whenever the phone is offline on first launch. The live settings always win.
import 'dart:convert';

Map<String, dynamic> pcdDefaultConfig() => Map<String, dynamic>.from(jsonDecode(_pcd) as Map);

const _pcd = r'''{
    "brand": {
        "id": "b0000000-0000-4000-8000-000000000003",
        "name": "Prime Concepts Detroit",
        "slug": "pcd",
        "timezone": "America/Detroit"
    },
    "content": {
        "slides": [
            {
                "name": "Prime29 Steakhouse",
                "label": "Steak on the grill and plated at Prime29 Steakhouse",
                "video": "asset:c5c3babbc6acec562ece7aa0e70b81d3.mp4",
                "poster": "asset:186479e8248588de3d15e9e901d2bb60.jpg"
            },
            {
                "name": "Sexy Steak",
                "label": "Australian Wagyu tomahawk at Sexy Steak",
                "video": "asset:7944209eb07f507df7e70157ab1f11ed.mp4",
                "poster": "asset:f3795045bdeb399d295716a545f182bb.jpg"
            },
            {
                "name": "Aurora Italiana",
                "label": "The kitchen and menu at Aurora Italiana",
                "video": "asset:9aa9a8f470a607b277c26826af546a6d.mp4",
                "poster": "asset:933e676a479fa2e6103929e0c44c12e1.jpg"
            },
            {
                "name": "Nara Sushi & Hibachi Steakhouse",
                "label": "Hibachi fire show at Nara Sushi & Hibachi Steakhouse",
                "video": "",
                "poster": "asset:20b4ab352a81b481da92f36b076de720.jpg"
            }
        ],
        "strings": {
            "nav_cut": "The Cut",
            "nav_edit": "The Edit",
            "nav_home": "Home",
            "nav_order": "Order",
            "nav_reserve": "Reserve",
            "checkout_note": "You pay on a secure payment page. Your order goes to the kitchen once the payment is confirmed.",
            "home_greeting": "Good {part}, {first}.",
            "concierge_name": "Prima",
            "membership_name": "The Cut"
        },
        "edit_dishes": [
            {
                "c": "64g",
                "f": "14g",
                "p": "22g",
                "id": "wt",
                "cal": 480,
                "img": "asset:9af97208342e4456c51bf7463a547ab4.jpg",
                "from": "Nara Sushi & Hibachi",
                "name": "White Tiger Roll",
                "price": 19
            },
            {
                "c": "86g",
                "f": "34g",
                "p": "42g",
                "id": "ck",
                "cal": 820,
                "img": "asset:c76c0bc7a770d6143def6f03edaf2a26.jpg",
                "from": "Nara Sushi & Hibachi",
                "name": "Chicken Katsu",
                "price": 26
            },
            {
                "c": "32g",
                "f": "8g",
                "p": "14g",
                "id": "sh",
                "cal": 260,
                "img": "asset:96c649b16797baeac252fca84ff5a6f1.jpg",
                "from": "Nara Sushi & Hibachi",
                "name": "Spring Hand Roll",
                "price": 9
            },
            {
                "id": "tt",
                "img": "asset:cbc5ad7ee139d7ccb47f68ea8324e5a1.jpg",
                "from": "Sexy Steak",
                "name": "Steak Tartare",
                "price": 25,
                "prime": true
            },
            {
                "id": "fm",
                "img": "asset:1329521208d3693eeb7fdc0ee282de00.jpg",
                "from": "Aurora Italiana",
                "name": "Fritto Misto",
                "price": 22,
                "prime": true
            },
            {
                "id": "mb",
                "img": "asset:8c3bdf7158497eb22e8b01dc2adf62b1.jpg",
                "from": "Aurora Italiana",
                "name": "Meatball Siciliano",
                "price": 23,
                "prime": true
            },
            {
                "id": "ts",
                "img": "asset:a22ecaa9f54868b5089ab213f27e8f82.jpg",
                "from": "Stoli’s Tavern",
                "name": "Spinach Dip",
                "price": 14,
                "prime": true
            },
            {
                "id": "lc",
                "img": "asset:8d78bad7b7e80ac935fd5c3cac3f5d25.jpg",
                "from": "Prime29 Steakhouse",
                "name": "Chocolate Lava Cake",
                "price": 14,
                "prime": true
            }
        ],
        "restaurants": [
            {
                "cat": "Steak",
                "img": "asset:a98002abc58296f0d56bc7322bb8130d.jpg",
                "name": "Prime29 Steakhouse",
                "type": "Steakhouse",
                "store_id": "e0000000-0000-4000-8000-000000000001",
                "venue_key": "prime"
            },
            {
                "cat": "Steak",
                "img": "asset:a5b3559bd26450320208e3f7f29cdbe4.jpg",
                "name": "Sexy Steak",
                "type": "Steakhouse",
                "store_id": "e0000000-0000-4000-8000-000000000002",
                "venue_key": "sexy"
            },
            {
                "cat": "Italian",
                "img": "asset:0491a7726b0d5e638f9b1dc91a596de0.jpg",
                "name": "Aurora Italiana",
                "type": "Italian",
                "store_id": "e0000000-0000-4000-8000-000000000003",
                "venue_key": "aurorawb"
            },
            {
                "cat": "Italian",
                "img": "asset:0491a7726b0d5e638f9b1dc91a596de0.jpg",
                "name": "Aurora Italiana · Commerce",
                "type": "Italian · Union Lake",
                "store_id": "e0000000-0000-4000-8000-000000000004",
                "venue_key": "auroralake"
            },
            {
                "cat": "Sushi",
                "img": "asset:2b964ef3dd0a63b87f35569d9e1bdc8a.jpg",
                "name": "Nara Sushi & Hibachi Steakhouse",
                "type": "Sushi & Hibachi",
                "store_id": "e0000000-0000-4000-8000-000000000005",
                "venue_key": "nara"
            },
            {
                "cat": "Bar",
                "img": "asset:a22ecaa9f54868b5089ab213f27e8f82.jpg",
                "name": "Stoli’s Tavern",
                "type": "Tavern",
                "store_id": "e0000000-0000-4000-8000-000000000006",
                "venue_key": "stolis"
            },
            {
                "cat": "Bar",
                "img": "asset:9cf595b56189e9070b6e17b4bb0b4078.jpg",
                "name": "The Boat House",
                "soon": true,
                "type": "Kitchen & Bar · Walled Lake"
            }
        ],
        "edit_stories": [
            {
                "h1": "Everybody knows",
                "h2": "your name.",
                "alt": "Stoli’s West Bloomfield",
                "cat": "Openings",
                "cta": "eatatstolis.com",
                "img": "asset:a22ecaa9f54868b5089ab213f27e8f82.jpg",
                "body": "Stoli’s West Bloomfield, our neighborhood tavern named for our own Stoli, opens this December at 6203 Orchard Lake Rd. The Double Smashed Burger, pool, darts, trivia Tuesdays and a 13th Hour late-night menu.",
                "href": "https://eatatstolis.com/",
                "kick": "Opening December"
            },
            {
                "h1": "The Boat House",
                "h2": "on Walled Lake.",
                "alt": "Sunset over Walled Lake with The Boat House logo",
                "cat": "Openings",
                "img": "asset:596c0108a95b03f66d490646c512159b.jpg",
                "body": "Prime Concepts Detroit has acquired The Beach Tiki Bar & Boil on the shores of Walled Lake. The Beach stays open as it is until renovation begins in spring 2027, then reopens as The Boat House, a kitchen, bar & café.",
                "kick": "The Latest Concept"
            },
            {
                "h1": "Aurora Italiana",
                "h2": "comes to Detroit.",
                "alt": "Rendering of the Aurora Italiana Detroit dining room and bar",
                "cat": "Openings",
                "img": "asset:73dd15b3917d3c714f8856409e586d19.jpg",
                "body": "Our third Aurora address is coming to downtown Detroit this winter, joining West Bloomfield and Commerce.",
                "kick": "Opening this winter"
            },
            {
                "h1": "The Cut.",
                "h2": "Socials · Vol. 01",
                "alt": "Members dancing at The Cut. Socials",
                "cat": "Events",
                "cta": "RSVP",
                "img": "asset:281989a53d0361fe739f4364488481fb.jpg",
                "body": "Our first members-only night, on the second floor at Sexy Steak. 8 PM to midnight. Cocktail attire, all black encouraged.",
                "href": "/social",
                "kick": "Members only · Fri, Jan 15"
            },
            {
                "h1": "Nara Nights.",
                "h2": "Stays at Nara.",
                "alt": "Sparklers and guests on Nara Nights",
                "cat": "Events",
                "cta": "Reserve",
                "img": "asset:02a32e5168cf4903184659fbeafea6a2.jpg",
                "body": "What happens at Nara stays at Nara. Fridays get louder in the sushi lounge, open until midnight.",
                "href": "/reserve",
                "kick": "Every Friday"
            },
            {
                "h1": "Ladies Night",
                "h2": "at Aurora.",
                "alt": "Friends sharing champagne and cocktails at a booth",
                "cat": "Events",
                "cta": "Reserve",
                "img": "asset:ca20a7b42bea98c82c2dcdd3eb2509bb.jpg",
                "body": "Every Thursday at Aurora Italiana West Bloomfield, with a different local host each week.",
                "href": "/reserve",
                "kick": "Thursdays"
            },
            {
                "h1": "Prime29",
                "h2": "Wine Series.",
                "alt": "Red wine poured into a row of glasses",
                "cat": "Events",
                "cta": "See events",
                "img": "asset:2b2bf90a1a5080e1244e3e4f27a1d5f1.jpg",
                "body": "An evening of wine and USDA Prime at Prime29 Steakhouse.",
                "href": "/reserve?view=events",
                "kick": "Thu, Feb 11 · 7 PM"
            },
            {
                "h1": "Give back",
                "h2": "while you dine.",
                "alt": "The Giving Dish: one dish per restaurant, 10% gives back",
                "cat": "Giving",
                "img": "asset:0d0ef32ad721827a172b19feca119c82.jpg",
                "body": "A portion of select dishes across our restaurants supports local kids through the Joe & Nora Barbat Family Foundation. Every meal is an opportunity to give.",
                "kick": "Every PCD restaurant"
            },
            {
                "h1": "People over",
                "h2": "product.",
                "alt": "An Aurora Italiana chef smiling on the line",
                "cat": "People",
                "cta": "Join the 500+",
                "img": "asset:553646a43a593277092d8ab8dfe33d8e.jpg",
                "body": "Prime Concepts Detroit proudly employs more than 500 people behind every plate, every pour and every service.",
                "kick": "500+ strong",
                "apply": true
            }
        ],
        "edit_specials": [
            {
                "img": "asset:3454a777b15ef5f6053dd09dd46928b7.jpg",
                "desc": "Pan-seared halibut accompanied with sweet corn, fresh spinach, cherry tomatoes and a creamy saffron sauce.",
                "name": "Pan Seared Halibut",
                "spot": "Aurora Italiana · West Bloomfield"
            },
            {
                "img": "asset:4532ef933bdfb1cbb84c2b2ac6f582fc.jpg",
                "desc": "Char-broiled Colorado lamb chops paired with a velvety red wine-braised lamb ragù risotto, finished with butter, Parmesan cheese and lamb mint jus.",
                "name": "Costolette d’Agnello con Risotto",
                "spot": "Aurora Italiana · West Bloomfield"
            },
            {
                "img": "asset:46a76d5dea660cb27df973dc73a17747.jpg",
                "desc": "5 oz split South African lobster tail, lobster chunks simmered in our spicy tomato pan sauce tossed with spaghetti.",
                "name": "Lobster Fra Diavolo",
                "spot": "Sexy Steak · Detroit"
            },
            {
                "img": "asset:342cb5b52c4be3d2edea561df1d4b3bf.jpg",
                "desc": "Fresh oysters topped with lump crab, seasoned bread crumbs, garlic butter and grilled to perfection.",
                "name": "Crab Grilled Oysters",
                "spot": "Sexy Steak · Detroit"
            }
        ]
    },
    "version": 5,
    "branding": {
        "fonts": {
            "body": "Poppins",
            "display": "Poppins"
        },
        "radius": {
            "card": 22,
            "input": 14,
            "button": 999
        },
        "tagline": "Every table in Detroit worth having.",
        "app_name": "Prime Concepts Detroit",
        "customer": {
            "dark": {
                "bg": "#171717",
                "dim": "#A3A3A0",
                "ink": "#F3F3F2",
                "nav": "#111111",
                "card": "#222222",
                "gold": "#E8B007",
                "mute": "#C9C9C6",
                "faint": "#6B6B68",
                "accent": "#F70206",
                "border": "#3A3A3A",
                "raised": "#2E2E2E",
                "success": "#17804A",
                "on_accent": "#FFFFFF"
            },
            "light": {
                "bg": "#F6F5F2",
                "dim": "#62625F",
                "ink": "#151515",
                "nav": "#FFFFFF",
                "card": "#FFFFFF",
                "gold": "#B88700",
                "mute": "#3E3E3C",
                "faint": "#9A9A96",
                "accent": "#D60005",
                "border": "#DAD7D1",
                "raised": "#EEECE8",
                "success": "#17804A",
                "on_accent": "#FFFFFF"
            },
            "allow_toggle": false,
            "default_mode": "dark"
        },
        "logo_url": "asset:d4cb1bf237420c2b255c51825cfddeff.png",
        "mark_url": "asset:f7468b0926216ac0301ce86218b557c5.png",
        "title_dot": true,
        "restaurant": {
            "dark": {
                "bg": "#171717",
                "dim": "#A3A3A0",
                "ink": "#F3F3F2",
                "nav": "#111111",
                "card": "#222222",
                "gold": "#E8B007",
                "mute": "#C9C9C6",
                "faint": "#6B6B68",
                "accent": "#F70206",
                "border": "#3A3A3A",
                "raised": "#2E2E2E",
                "success": "#17804A",
                "on_accent": "#FFFFFF"
            },
            "light": {
                "bg": "#F6F5F2",
                "dim": "#62625F",
                "ink": "#151515",
                "nav": "#FFFFFF",
                "card": "#FFFFFF",
                "gold": "#B88700",
                "mute": "#3E3E3C",
                "faint": "#9A9A96",
                "accent": "#D60005",
                "border": "#DAD7D1",
                "raised": "#EEECE8",
                "success": "#17804A",
                "on_accent": "#FFFFFF"
            },
            "allow_toggle": true,
            "default_mode": "dark"
        },
        "short_name": "PCD",
        "kitchen_name": "PCD Kitchen"
    },
    "features": {
        "tips": true,
        "events": true,
        "offers": true,
        "pickup": true,
        "wallet": true,
        "rewards": true,
        "socials": true,
        "delivery": true,
        "ordering": true,
        "the_edit": true,
        "concierge": true,
        "gift_cards": true,
        "home_video": true,
        "default_tip": 18,
        "tip_presets": [
            15,
            18,
            20,
            25
        ],
        "reservations": true,
        "guest_checkout": true,
        "holiday_effects": true,
        "pay_with_points": true
    },
    "holidays": {
        "auto": true,
        "active": null,
        "themes": {
            "diwali": {
                "end": "11-10",
                "name": "Diwali",
                "emoji": "🪔",
                "start": "11-06",
                "banner": {
                    "title": "Happy Diwali.",
                    "subtitle": "Celebrate with family at PCD.",
                    "cta_label": "Reserve",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#F4A100",
                    "accent2": "#C2185B"
                },
                "effect": "diyas",
                "enabled": false
            },
            "easter": {
                "end": "04-05",
                "name": "Easter",
                "emoji": "🌷",
                "start": "04-02",
                "banner": {
                    "title": "Easter brunch.",
                    "subtitle": "Gather the family at Aurora.",
                    "cta_label": "Reserve",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#B57EDC",
                    "accent2": "#FFE48A"
                },
                "effect": "petals",
                "enabled": false
            },
            "game_day": {
                "end": "09-07",
                "name": "Game Day",
                "emoji": "🏈",
                "start": "09-07",
                "banner": {
                    "title": "Game day downtown.",
                    "subtitle": "Dinner at Sexy Steak before kickoff.",
                    "cta_label": "Reserve",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#0076B6",
                    "accent2": "#B0B7BC"
                },
                "effect": "confetti",
                "enabled": false
            },
            "hanukkah": {
                "end": "12-12",
                "name": "Hanukkah",
                "emoji": "🕎",
                "start": "12-04",
                "banner": {
                    "title": "Happy Hanukkah.",
                    "subtitle": "Eight nights, one great table.",
                    "cta_label": "Reserve",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#2E6BD9",
                    "accent2": "#E8EEF9"
                },
                "effect": "sparkles",
                "enabled": false
            },
            "july_4th": {
                "end": "07-04",
                "name": "Fourth of July",
                "emoji": "🎇",
                "start": "07-01",
                "banner": {
                    "title": "Happy Fourth.",
                    "subtitle": "Patio tables on the lake.",
                    "cta_label": "Reserve",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#C8102E",
                    "accent2": "#2B4C9B"
                },
                "effect": "fireworks",
                "enabled": true
            },
            "new_year": {
                "end": "01-02",
                "name": "New Year",
                "emoji": "🎆",
                "start": "12-30",
                "banner": {
                    "title": "Ring it in.",
                    "subtitle": "New Year’s Eve tables are going fast.",
                    "cta_label": "Reserve",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#D4AF37",
                    "accent2": "#FFFFFF"
                },
                "effect": "fireworks",
                "enabled": true
            },
            "christmas": {
                "end": "12-26",
                "name": "Christmas",
                "emoji": "🎄",
                "start": "12-01",
                "banner": {
                    "title": "The holidays are here.",
                    "subtitle": "Holiday parties, gift cards and Christmas Eve tables.",
                    "cta_label": "Plan a party",
                    "cta_route": "/events"
                },
                "colors": {
                    "accent": "#C8102E",
                    "accent2": "#1E7B4A"
                },
                "effect": "snow",
                "enabled": true
            },
            "halloween": {
                "end": "10-31",
                "name": "Halloween",
                "emoji": "🎃",
                "start": "10-24",
                "banner": {
                    "title": "Something wicked.",
                    "subtitle": "Costume night at Nara, Friday.",
                    "cta_label": "See events",
                    "cta_route": "/reserve?view=events"
                },
                "colors": {
                    "accent": "#FF7518",
                    "accent2": "#6B2FA3"
                },
                "effect": "bats",
                "enabled": true
            },
            "valentines": {
                "end": "02-14",
                "name": "Valentine’s Day",
                "emoji": "❤️",
                "start": "02-07",
                "banner": {
                    "title": "Date night, handled.",
                    "subtitle": "Book a Valentine’s table for two.",
                    "cta_label": "Reserve",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#E8336D",
                    "accent2": "#FFC2D4"
                },
                "effect": "hearts",
                "enabled": true
            },
            "fathers_day": {
                "end": "06-21",
                "name": "Father’s Day",
                "emoji": "🥩",
                "start": "06-15",
                "banner": {
                    "title": "Steak for Dad.",
                    "subtitle": "Prime29 and Sexy Steak, Sunday.",
                    "cta_label": "Reserve",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#2C6FB7",
                    "accent2": "#FFFFFF"
                },
                "effect": "none",
                "enabled": true
            },
            "mothers_day": {
                "end": "05-10",
                "name": "Mother’s Day",
                "emoji": "💐",
                "start": "05-04",
                "banner": {
                    "title": "For Mom.",
                    "subtitle": "Brunch and dinner tables this weekend.",
                    "cta_label": "Reserve",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#E07A9B",
                    "accent2": "#FFFFFF"
                },
                "effect": "petals",
                "enabled": true
            },
            "st_patricks": {
                "end": "03-17",
                "name": "St. Patrick’s Day",
                "emoji": "☘️",
                "start": "03-14",
                "banner": {
                    "title": "Get lucky at Stoli’s.",
                    "subtitle": "Pints, Reubens and live music.",
                    "cta_label": "Order now",
                    "cta_route": "/order"
                },
                "colors": {
                    "accent": "#1F9D55",
                    "accent2": "#F5C542"
                },
                "effect": "shamrocks",
                "enabled": true
            },
            "thanksgiving": {
                "end": "11-27",
                "name": "Thanksgiving",
                "emoji": "🍂",
                "start": "11-20",
                "banner": {
                    "title": "Give thanks.",
                    "subtitle": "Thanksgiving dinner, no dishes.",
                    "cta_label": "Reserve",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#C0662B",
                    "accent2": "#E8B007"
                },
                "effect": "leaves",
                "enabled": true
            },
            "lunar_new_year": {
                "end": "02-24",
                "name": "Lunar New Year",
                "emoji": "🏮",
                "start": "02-17",
                "banner": {
                    "title": "Happy Lunar New Year.",
                    "subtitle": "Celebrate at Nara this week.",
                    "cta_label": "Reserve at Nara",
                    "cta_route": "/reserve"
                },
                "colors": {
                    "accent": "#E0181B",
                    "accent2": "#F5C542"
                },
                "effect": "lanterns",
                "enabled": false
            }
        },
        "apply_to": [
            "customer",
            "restaurant"
        ]
    }
}''';
