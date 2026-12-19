// Content from the PCD design: restaurants, menu, events. Image names are the design export's.

class Resto {
  const Resto(this.name, this.img, this.type, this.cat, {this.soon = false});
  final String name, img, type, cat;
  final bool soon;
}

const restaurants = [
  Resto('Prime29 Steakhouse', 'a98002abc58296f0d56bc7322bb8130d.jpg', 'Steakhouse', 'Steak'),
  Resto('Sexy Steak', 'a5b3559bd26450320208e3f7f29cdbe4.jpg', 'Steakhouse', 'Steak'),
  Resto('Aurora Italiana', '0491a7726b0d5e638f9b1dc91a596de0.jpg', 'Italian', 'Italian'),
  Resto('Nara Sushi & Hibachi Steakhouse', '2b964ef3dd0a63b87f35569d9e1bdc8a.jpg', 'Sushi & Hibachi', 'Sushi'),
  Resto('Stoli’s Tavern', 'a22ecaa9f54868b5089ab213f27e8f82.jpg', 'Tavern', 'Bar'),
  Resto('The Boat House', '9cf595b56189e9070b6e17b4bb0b4078.jpg', 'Kitchen & Bar · Walled Lake', 'Bar', soon: true),
];

class Dish {
  const Dish(this.id, this.name, this.price, this.img, {this.cal, this.p, this.f, this.c, this.from = 'Nara Sushi & Hibachi', this.prime = false});
  final String id, name, img, from;
  final int price;
  final int? cal;
  final String? p, f, c;
  final bool prime;
}

const dishes = [
  Dish('wt', 'White Tiger Roll', 19, '9af97208342e4456c51bf7463a547ab4.jpg', cal: 480, p: '22g', f: '14g', c: '64g'),
  Dish('ck', 'Chicken Katsu', 26, 'c76c0bc7a770d6143def6f03edaf2a26.jpg', cal: 820, p: '42g', f: '34g', c: '86g'),
  Dish('sh', 'Spring Hand Roll', 9, '96c649b16797baeac252fca84ff5a6f1.jpg', cal: 260, p: '14g', f: '8g', c: '32g'),
  Dish('tt', 'Steak Tartare', 25, 'cbc5ad7ee139d7ccb47f68ea8324e5a1.jpg', from: 'Sexy Steak', prime: true),
  Dish('fm', 'Fritto Misto', 22, '1329521208d3693eeb7fdc0ee282de00.jpg', from: 'Aurora Italiana', prime: true),
  Dish('mb', 'Meatball Siciliano', 23, '8c3bdf7158497eb22e8b01dc2adf62b1.jpg', from: 'Aurora Italiana', prime: true),
  Dish('ts', 'Spinach Dip', 14, 'a22ecaa9f54868b5089ab213f27e8f82.jpg', from: 'Stoli’s Tavern', prime: true),
  Dish('lc', 'Chocolate Lava Cake', 14, '8d78bad7b7e80ac935fd5c3cac3f5d25.jpg', from: 'Prime29 Steakhouse', prime: true),
];

Dish dish(String id) => dishes.firstWhere((d) => d.id == id);

String money(num n) => '\$${n.toStringAsFixed(2)}';

/// Home reel: one clip per restaurant.
class Slide {
  const Slide(this.name, this.video, this.poster, this.label);
  final String name, poster, label;
  final String? video;
}

const pcdSlides = [
  Slide('Prime29 Steakhouse', 'c5c3babbc6acec562ece7aa0e70b81d3.mp4', '186479e8248588de3d15e9e901d2bb60.jpg', 'Steak on the grill and plated at Prime29 Steakhouse'),
  Slide('Sexy Steak', '7944209eb07f507df7e70157ab1f11ed.mp4', 'f3795045bdeb399d295716a545f182bb.jpg', 'Australian Wagyu tomahawk at Sexy Steak'),
  Slide('Aurora Italiana', '9aa9a8f470a607b277c26826af546a6d.mp4', '933e676a479fa2e6103929e0c44c12e1.jpg', 'The kitchen and menu at Aurora Italiana'),
  // The fourth clip was missing from the design export; its poster frame is shown instead.
  Slide('Nara Sushi & Hibachi Steakhouse', null, '20b4ab352a81b481da92f36b076de720.jpg', 'Hibachi fire show at Nara Sushi & Hibachi Steakhouse'),
];
