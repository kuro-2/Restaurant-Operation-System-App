-- Stripe shows a logo about 28 pixels high, too small to read PCD's. A square icon beside the restaurant's name works.
update pay.apps set look = (look - 'logo') || '{"icon": "https://kuro-2.github.io/Restaurant-Operation-System-App/payments/img/pcd-icon.png"}'
 where name = 'PCD' and look->>'logo' = 'https://kuro-2.github.io/Restaurant-Operation-System-App/payments/img/pcd-logo.png';
