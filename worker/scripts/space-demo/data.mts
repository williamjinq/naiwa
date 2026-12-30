/** What the two demo spaces hold, in both of the app's languages. Coordinates and photos come from Wikimedia. */
type T = [zh: string, en: string];
type Stop = [id: string, photo: string, time: string, lat: number, lng: number, title: T, note: T, detail?: T];

/** Demo photo id → its file on Wikimedia Commons. Licence and author are read from there (export.mts --pictures). */
export const PHOTOS: Record<string, string> = {
  img_demobyodo0: 'Phoenix Hall, Byodo-in 20210721-4.jpg',
  img_demonishik: 'Nishiki Ichiba by matsuyuki.jpg',
  img_demoponto0: 'Pontocho Alley, Kyoto - Flickr - Sergiy Galyonkin.jpg',
  img_demoyasaka: 'Yasaka Shrine @ Kyoto (13310608263).jpg',
  img_demokiyomi: 'Kiyomizu-dera, Kyoto, November 2016 -02.jpg',
  img_demonanzen: 'Nanzen-ji, Kyoto - Nanzenji7348.jpg',
  img_demotetsug: 'Tetsugakunomichi01.jpg',
  img_demoginkak: 'Kyoto Ginkaku-ji Ginkaku 01.jpg',
  img_demotofuku: 'Kyoto Tofuku-ji Honbo-Garten 1.jpg',
  img_demokyocer: 'Kyoto Municipal Museum of Art 1933 ⅱ.jpg',
  img_demostairs: '京都駅大階段.jpg',
  img_demoujigam: 'Ujigami-jinja, honden.jpg',
  img_demoinari0: 'Torii path with lantern at Fushimi Inari Taisha Shrine, Kyoto, Japan.jpg',
  img_demotogets: 'Togetsukyo Bridge and river weir in Arashiyama, Kyoto, May 2023.jpg',
  img_demobamboo: '2021 Sagano Bamboo forest in Arashiyama, Kyoto, Japan.jpg',
  img_demotenryu: 'Tenryuji Kyoto02s3s4500.jpg',
};

const DAYS: Array<[id: string, date: string, title: T, stops: Stop[]]> = [
  ['d1', '2026-12-23', ['刚到，先在河边走走', 'Just landed, an easy evening'], [
    ['nishiki', 'img_demonishik', '15:00', 35.005, 135.765, ['锦市场', 'Nishiki Market'], ['边走边吃，傍晚就陆续关门', 'Snack your way through; it winds down by dusk']],
    ['ponto', 'img_demoponto0', '17:30', 35.008, 135.7711, ['先斗町', 'Pontocho'], ['窄巷子，灯亮了才好看', 'A narrow lane, best once the lanterns are on']],
    ['yasaka', 'img_demoyasaka', '19:30', 35.0036, 135.7786, ['八坂神社', 'Yasaka Shrine'], ['晚上也开着，人少', 'Open at night, and quiet']],
  ]],
  ['d2', '2026-12-24', ['东山，一路往北走', 'Higashiyama, walking north'], [
    ['kiyomizu', 'img_demokiyomi', '8:00', 34.9948, 135.785, ['清水寺', 'Kiyomizu-dera'], ['一早就开门，赶在人多之前', 'Opens early; be there before the crowds']],
    ['nanzen', 'img_demonanzen', '10:30', 35.012, 135.7944, ['南禅寺', 'Nanzen-ji'], ['看那座红砖水道桥', 'For the red-brick aqueduct']],
    ['tetsugaku', 'img_demotetsug', '11:30', 35.0205, 135.7955, ['哲学之道', "Philosopher's Path"], ['沿着水渠走，半个多小时', 'Along the canal, a bit over half an hour']],
    ['ginkaku', 'img_demoginkak', '13:00', 35.0269, 135.7982, ['银阁寺', 'Ginkaku-ji'], ['走上后山能看到全城', 'Climb the hill behind it for the view']],
  ]],
  ['d3', '2026-12-25', ['安静的寺院，早点去', 'Quiet temples, so go early'], [
    ['tofuku', 'img_demotofuku', '9:00', 34.9757, 135.7737, ['东福寺', 'Tofuku-ji'], ['刚开门最清静', 'Quietest right at opening'], ['先看方丈庭园，南庭的石头和北庭的苔藓方格都在这里。', 'Start with the Hojo gardens: the standing stones to the south, the moss checkerboard to the north.']],
    ['kyocera', 'img_demokyocer', '11:00', 35.0128, 135.7836, ['京瓷美术馆', 'Kyocera Museum of Art'], ['馆内有咖啡，坐一会儿', 'There is a café inside, sit for a while']],
    ['stairs', 'img_demostairs', '18:00', 34.9856, 135.7589, ['京都站大阶梯', 'Kyoto Station stairs'], ['天黑以后看灯', 'Go after dark for the lights']],
  ]],
  ['d4', '2026-12-26', ['去宇治，回程看鸟居', 'Uji, then the gates on the way back'], [
    ['byodo', 'img_demobyodo0', '9:30', 34.8893, 135.8077, ['平等院', 'Byodo-in'], ['凤凰堂里面要当场领号', 'Seeing inside the Phoenix Hall needs a ticket from the spot']],
    ['ujigami', 'img_demoujigam', '11:00', 34.8921, 135.8114, ['宇治上神社', 'Ujigami Shrine'], ['过了宇治川就到，很小很老', 'Just over the river; tiny and very old']],
    ['inari', 'img_demoinari0', '14:30', 34.9669, 135.7731, ['伏见稻荷大社', 'Fushimi Inari'], ['走到半山腰就够了', 'Halfway up is far enough']],
  ]],
  ['d5', '2026-12-27', ['岚山收尾', 'Arashiyama to finish'], [
    ['togetsu', 'img_demotogets', '8:30', 35.0128, 135.6777, ['渡月桥', 'Togetsukyo Bridge'], ['早上河面有雾', 'Mist on the river in the morning']],
    ['bamboo', 'img_demobamboo', '9:00', 35.0168, 135.6713, ['嵯峨野竹林', 'Sagano bamboo grove'], ['九点以后人就多了', 'It fills up after nine']],
    ['tenryu', 'img_demotenryu', '10:00', 35.016, 135.6738, ['天龙寺', 'Tenryu-ji'], ['在池边坐下，不用赶', 'Sit by the pond, no hurry']],
  ]],
];
/** The Kamo, Uji and Katsura rivers, through their bridges. */
const WATER = [
  [[35.06, 135.7585], [35.0299, 135.7714], [35.0171, 135.7708], [35.0091, 135.7717], [35.0038, 135.7715], [34.9957, 135.7676], [34.9893, 135.7672], [34.972, 135.7665], [34.955, 135.752]],
  [[34.8815, 135.8175], [34.8902, 135.8094], [34.8929, 135.8062], [34.9164, 135.79], [34.931, 135.768]],
  [[35.0165, 135.667], [35.0128, 135.6777], [35.0016, 135.6897], [34.98, 135.706]],
];

const CLOTHES: Array<[id: string, name: T, category: number, color: T]> = [
  ['img_demo00coat', ['羊毛大衣', 'Wool coat'], 0, ['燕麦色', 'Oat']],
  ['img_demo00knit', ['圆领针织', 'Crew knit'], 1, ['灰色', 'Grey']],
  ['img_demo0jeans', ['直筒牛仔裤', 'Straight jeans'], 2, ['蓝色', 'Blue']],
  ['img_demo0scarf', ['燕麦围巾', 'Oat scarf'], 4, ['燕麦色', 'Oat']],
  ['img_demo0shell', ['防风外套', 'Shell jacket'], 0, ['深灰', 'Dark grey']],
  ['img_democardig', ['奶白开衫', 'Cream cardigan'], 1, ['奶白', 'Cream']],
  ['img_demorunner', ['银色跑鞋', 'Silver runners'], 3, ['银色', 'Silver']],
  ['img_demopuffer', ['短款羽绒服', 'Short puffer'], 0, ['奶白', 'Cream']],
  ['img_demoslacks', ['黑色西裤', 'Black trousers'], 2, ['黑色', 'Black']],
  ['img_demo0hiker', ['棕色徒步鞋', 'Brown hikers'], 3, ['棕色', 'Brown']],
  ['img_demo000tee', ['条纹 T 恤', 'Striped tee'], 1, ['蓝白', 'Navy and white']],
  ['img_demo0skirt', ['灯芯绒半裙', 'Corduroy skirt'], 2, ['焦糖色', 'Caramel']],
];
const CATEGORIES: T[] = [['外套', 'Outerwear'], ['上衣', 'Tops'], ['下装', 'Bottoms'], ['鞋', 'Shoes'], ['配饰', 'Accessories']];
const OUTFITS: Array<[date: string, note: T, items: string[]]> = [
  ['2026-12-25', ['寺院走一天', 'Temples all day'], ['coat', 'knit', 'jeans', 'runner']],
  ['2026-12-26', ['宇治，风大', 'Uji, windy'], ['puffer', 'cardig', 'slacks', 'hiker']],
  ['2026-12-27', ['岚山，早上冷', 'Arashiyama, cold early'], ['shell', 'tee', 'jeans', 'scarf']],
];

export function demoData(n: 0 | 1) {
  const item = (word: string) => CLOTHES.find(([id]) => id.includes(word))![0].slice(4);
  return {
    trip: {
      title: ['京都 5 天', 'Kyoto, 5 days'][n], note: ['12 月 23 日到 27 日', 'Dec 23 to 27'][n], photo: 'img_demobyodo0', day: 'd3', water: WATER,
      days: DAYS.map(([id, date, title, stops]) => ({
        id, date, title: title[n],
        stops: stops.map(([sid, photo, time, lat, lng, name, note, detail]) => ({ id: sid, time, title: name[n], note: note[n], ...(detail ? { detail: detail[n] } : {}), photo, lat, lng })),
      })),
    },
    wardrobe: {
      text: n
        ? { title: 'My wardrobe', count: ' pieces', from: ', recognised from your outfit photos', outfits: 'What to wear in Kyoto', ask: 'Pick outfits for me', askText: 'Pick outfits for the Kyoto days from my wardrobe', empty: 'Take a photo of each piece, or pick some you have.' }
        : { title: '我的衣橱', count: ' 件', from: '，从你的穿搭照片里认出来的', outfits: '京都每天穿什么', ask: '让奶蛙重新搭一遍', askText: '从我的衣橱里，把京都这几天重新搭一遍', empty: '给衣服拍张照，或者从相册里挑几张。' },
      trip: 'demo_kyoto',
      outfits: OUTFITS.map(([date, note, items], i) => ({ id: `o${i + 1}`, date, note: note[n], items: items.map(item) })),
      items: CLOTHES.map(([photo, name, category, color]) => ({ id: photo.slice(4), name: name[n], photo, category: CATEGORIES[category][n], color: color[n] })),
    },
  };
}
