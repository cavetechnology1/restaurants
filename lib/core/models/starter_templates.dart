/// Starter categories by business type - the same list as the web/mobile
/// `applyStarterTemplate` function (functions/shops/starterTemplates.js),
/// so a shop that starts here, offline, gets the same categories.
/// Each entry is (English, Arabic).
const starterTemplates = <String, List<(String, String)>>{
  'bakery': [
    ('Manakish', 'مناقيش'),
    ('Pastries & sweets', 'معجنات وحلويات'),
    ('Drinks', 'مشروبات'),
  ],
  'restaurant': [
    ('Starters', 'مقبلات'),
    ('Main dishes', 'أطباق رئيسية'),
    ('Drinks', 'مشروبات'),
  ],
  'cafe': [
    ('Hot drinks', 'مشروبات ساخنة'),
    ('Cold drinks', 'مشروبات باردة'),
    ('Snacks & desserts', 'سناكات وحلويات'),
  ],
  'clothing': [('Women', 'نسائي'), ('Men', 'رجالي'), ('Kids', 'أطفال')],
  'grocery': [
    ('Food', 'مواد غذائية'),
    ('Drinks', 'مشروبات'),
    ('Cleaning & household', 'منظفات ومستلزمات منزلية'),
  ],
  'beauty': [
    ('Skincare', 'العناية بالبشرة'),
    ('Makeup', 'مكياج'),
    ('Fragrances', 'عطور'),
  ],
  'electronics': [
    ('Phones', 'هواتف'),
    ('Accessories', 'إكسسوارات'),
    ('Chargers & cables', 'شواحن وكابلات'),
  ],
  'toys': [
    ('Toys & games', 'ألعاب'),
    ('Baby essentials', 'مستلزمات الأطفال'),
    ('School & crafts', 'قرطاسية وأشغال يدوية'),
  ],
  'gifts': [
    ('Jewelry & accessories', 'مجوهرات وإكسسوارات'),
    ('Bags', 'حقائب'),
    ('Gifts', 'هدايا'),
  ],
  'plants': [
    ('Indoor plants', 'نباتات داخلية'),
    ('Flowers & bouquets', 'زهور وباقات'),
    ('Pots & care', 'أصص ومستلزمات العناية'),
  ],
  'pharmacy': [
    ('Medicines', 'أدوية'),
    ('Vitamins & personal care', 'فيتامينات وعناية شخصية'),
    ('Baby care', 'مستلزمات الأطفال'),
  ],
  'other': [],
};
