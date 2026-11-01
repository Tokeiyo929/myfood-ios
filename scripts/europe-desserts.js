// 欧洲各国代表甜品清单（categories 表种子数据）
// name = categories.name（唯一），parentcategories = 国家名，必须与
// miniprogram/map-package/mapdata/europe.js 的中文国家名完全一致才能在地图上涂色/分组。
// 争议归属采用最广泛的说法，注释说明。
module.exports = [
  // 意大利
  { name: '提拉米苏', parentcategories: '意大利' },        // 威尼托，共识
  { name: '意式奶冻', parentcategories: '意大利' },        // Panna cotta 皮埃蒙特
  { name: '意式冰淇淋', parentcategories: '意大利' },      // Gelato
  { name: '卡诺里', parentcategories: '意大利' },          // Cannoli 西西里
  { name: '潘娜托尼', parentcategories: '意大利' },        // Panettone 米兰
  { name: '杏仁小饼', parentcategories: '意大利' },        // Amaretti
  // 法国
  { name: '歌剧院', parentcategories: '法国' },            // Opera cake，巴黎 Dalloyau
  { name: '马卡龙', parentcategories: '法国' },            // 源自意大利传入，最广泛归法国
  { name: '玛德琳', parentcategories: '法国' },            // Madeleine 洛林
  { name: '可露丽', parentcategories: '法国' },            // Canelé 波尔多
  { name: '闪电泡芙', parentcategories: '法国' },          // Éclair
  { name: '千层酥', parentcategories: '法国' },            // Mille-feuille / 拿破仑
  { name: '焦糖布丁', parentcategories: '法国' },          // Crème brûlée，法国/加泰罗尼亚/英国均主张，最广泛归法国
  { name: '反烤苹果塔', parentcategories: '法国' },        // Tarte Tatin
  { name: '蒙布朗', parentcategories: '法国' },            // 法/意争议，最广泛归法国（Angelina Paris）
  { name: '慕斯蛋糕', parentcategories: '法国' },          // Mousse
  // 奥地利
  { name: '萨赫蛋糕', parentcategories: '奥地利' },        // Sachertorte 维也纳，共识
  { name: '苹果卷', parentcategories: '奥地利' },          // Apfelstrudel，奥/匈争议，最广泛归奥地利
  { name: '皇帝煎饼', parentcategories: '奥地利' },        // Kaiserschmarrn
  // 德国
  { name: '黑森林蛋糕', parentcategories: '德国' },        // Schwarzwälder Kirschtorte，共识
  { name: '圣诞史多伦', parentcategories: '德国' },        // Stollen 德累斯顿
  { name: '纽伦堡姜饼', parentcategories: '德国' },        // Lebkuchen
  // 瑞士
  { name: '瑞士卷', parentcategories: '瑞士' },            // 拉鲁斯称 gâteau roulé/roulé suisse，"suisse"为店号式美称，起源中欧无定论；按名称归属瑞士
  { name: '蛋白霜', parentcategories: '瑞士' },            // Meringue，梅林根 Gasparini 起源说（拉鲁斯式词条共识）
  // 比利时
  { name: '比利时华夫饼', parentcategories: '比利时' },
  // 荷兰
  { name: '焦糖松饼', parentcategories: '荷兰' },          // Stroopwafel
  // 葡萄牙
  { name: '葡式蛋挞', parentcategories: '葡萄牙' },        // Pastel de nata 里斯本，共识
  // 西班牙
  { name: '巴斯克蛋糕', parentcategories: '法国' },        // 拉鲁斯：gâteau basque 为法语区巴斯克特色点心（Ascain 推广）→ 法国；现代"巴斯克焦糖芝士蛋糕"出自西班牙圣塞巴斯蒂安 La Viña
  { name: '西班牙油条', parentcategories: '西班牙' },      // Churros，西/葡/中国起源说均有，最广泛归西班牙
  { name: '加泰罗尼亚布丁', parentcategories: '西班牙' },  // Crema Catalana
  // 英国
  { name: '司康饼', parentcategories: '英国' },            // Scone，苏格兰起源归英国
  { name: '查佛蛋糕', parentcategories: '英国' },          // Trifle
  { name: '维多利亚海绵蛋糕', parentcategories: '英国' },
  { name: '太妃糖布丁', parentcategories: '英国' },        // Sticky toffee pudding
  { name: '香蕉太妃派', parentcategories: '英国' },        // Banoffee pie
  // 丹麦
  { name: '丹麦酥', parentcategories: '丹麦' },            // 技艺源自维也纳，名称归属丹麦最广泛
  // 瑞典
  { name: '肉桂卷', parentcategories: '瑞典' },            // Kanelbulle，瑞典/丹麦争议，瑞典最广泛
  { name: '公主蛋糕', parentcategories: '瑞典' },          // Prinsesstårta
  // 波兰
  { name: '波兰甜甜圈', parentcategories: '波兰' },        // Pączki
  { name: '波兰芝士蛋糕', parentcategories: '波兰' },      // Sernik
  // 匈牙利
  { name: '烟囱卷', parentcategories: '匈牙利' },          // Kürtőskalács，特兰西瓦尼亚起源，最广泛归匈牙利
  // 俄罗斯
  { name: '蜂蜜千层蛋糕', parentcategories: '俄罗斯' },    // Medovik
  // 乌克兰
  { name: '奶酪松饼', parentcategories: '乌克兰' },        // Syrniki
  // 希腊
  { name: '芝士蛋糕', parentcategories: '希腊' },          // 起源古希腊（最广泛引用）；现代纽约式为美国
  // 土耳其
  { name: '果仁蜜饼', parentcategories: '土耳其' },        // Baklava，奥斯曼起源说最广泛（欧盟 2013 官方裁定 Gaziantep）
  // 类别页按名匹配时新增的两个品类，补录进种子文件
  { name: '千层蛋糕', parentcategories: '法国' },          // 法式 mille-crêpe，国内烘焙通称"法式千层"
  { name: '泡芙', parentcategories: '法国' },              // 法式 choux 泡芙
];
