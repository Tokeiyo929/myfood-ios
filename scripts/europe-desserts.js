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
  // ===== 全欧补全（各国代表甜品第二轮）=====
  // 英国/爱尔兰
  { name: '伊顿麦斯', parentcategories: '英国' },          // Eton mess，伊顿公学草莓奶油碎蛋白霜
  { name: '热十字面包', parentcategories: '英国' },        // Hot cross buns，复活节传统
  { name: '爱尔兰葡萄干面包', parentcategories: '爱尔兰' }, // Barmbrack，万圣节传统
  // 德语区
  { name: '柏林果酱包', parentcategories: '德国' },        // Berliner，果酱夹心炸面团
  { name: '林茨蛋糕', parentcategories: '奥地利' },        // Linzer torte，现存最古老蛋糕配方
  { name: '楚格樱桃蛋糕', parentcategories: '瑞士' },      // Zuger Kirschtorte，樱桃酒layer蛋糕
  // 意大利补充
  { name: '那不勒斯千叶酥', parentcategories: '意大利' },  // Sfogliatella，扇贝状千层酥
  { name: '意式杏仁脆饼', parentcategories: '意大利' },    // Cantucci/biscotti，托斯卡纳蘸酒脆饼
  // 伊比利亚补充
  { name: '马略卡螺旋面包', parentcategories: '西班牙' },  // Ensaimada，猪油螺旋发酵面包
  { name: '西班牙杏仁酥饼', parentcategories: '西班牙' },  // Polvorón，圣诞杏仁酥
  { name: '蛋黄软糕', parentcategories: '葡萄牙' },        // Ovos moles de Aveiro，修道院蛋黄甜点
  // 低地国家补充
  { name: '焦糖印花酥饼', parentcategories: '比利时' },    // Speculoos，Biscoff 圣诞风车印花
  { name: '荷兰小松饼', parentcategories: '荷兰' },        // Poffertjes，迷你蓬松小饼配黄油糖粉
  // 北欧
  { name: '丹麦球形松饼', parentcategories: '丹麦' },      // Æbleskiver，球形松饼配果酱糖粉
  { name: '塞姆拉奶油面包', parentcategories: '瑞典' },    // Semla，胖星期二杏仁奶油面包
  { name: '挪威蛋卷', parentcategories: '挪威' },          // Krumkake，华夫铁模薄脆蛋卷
  { name: '鲁内贝格蛋糕', parentcategories: '芬兰' },      // Runebergintorttu，诗人鲁内贝格纪念蛋糕
  { name: '冰岛梅干层糕', parentcategories: '冰岛' },      // Vínarterta，冰岛国民节日蛋糕
  // 中东欧
  { name: '捷克果酱酥饼', parentcategories: '捷克' },      // Koláče，圆形果酱酥饼
  { name: '布拉迪斯拉发羊角酥', parentcategories: '斯洛伐克' }, // Bratislavské rožky，坚果羊角卷
  { name: '多博什蛋糕', parentcategories: '匈牙利' },      // Dobos torta，巧克力焦糖六层蛋糕
  { name: '波蒂察核桃卷', parentcategories: '斯洛文尼亚' }, // Potica，国宴核桃卷
  { name: '波兰罂粟籽卷', parentcategories: '波兰' },      // Makowiec，圣诞罂粟籽卷
  { name: '立陶宛树蛋糕', parentcategories: '立陶宛' },    // Šakotis，树刺状年轮蛋糕
  { name: '鸟奶蛋糕', parentcategories: '俄罗斯' },        // Ptichye moloko，苏联名点絮状奶油糕
  { name: '图拉姜饼', parentcategories: '俄罗斯' },        // Tula pryanik，印花蜂蜜姜饼
  { name: '基辅蛋糕', parentcategories: '乌克兰' },        // Kyiv cake，蛋白榛子奶油蛋糕
  // 巴尔干
  { name: '弗里图莱炸球', parentcategories: '克罗地亚' },  // Fritule，圣诞炸面团球
  { name: '糖水酿苹果', parentcategories: '波黑' },        // Tufahija，糖水苹果酿核桃
  { name: '罗马尼亚奶酪甜甜圈', parentcategories: '罗马尼亚' }, // Papanași，炸奶酪圈配酸奶油果酱
  { name: '保加利亚南瓜酥卷', parentcategories: '保加利亚' },   // Tikvenik，南瓜核桃酥皮卷
  { name: '三奶蛋糕', parentcategories: '阿尔巴尼亚' },    // Trileçe，风靡巴尔干的三种奶蛋糕
  // 东南欧/高加索/黎凡特
  { name: '希腊蜂蜜炸球', parentcategories: '希腊' },      // Loukoumades，蜂蜜肉桂炸球
  { name: '希腊牛奶酥皮派', parentcategories: '希腊' },    // Galaktoboureko，牛奶馅酥皮派
  { name: '土耳其软糖', parentcategories: '土耳其' },      // Lokum/Turkish delight
  { name: '土耳其米布丁', parentcategories: '土耳其' },    // Sütlaç，烤箱焦皮米布丁
  { name: '鲁格拉赫', parentcategories: '以色列' },        // Rugelach，果酱坚果卷酥
  { name: '格鲁吉亚核桃糖葫芦', parentcategories: '格鲁吉亚' }, // Churchkhela，葡萄汁煮核桃串
  { name: '亚美尼亚嘎塔酥饼', parentcategories: '亚美尼亚' },   // Gata，甜酥皮点心
  // 微型国家里确有国民甜品的
  { name: '卢森堡李子挞', parentcategories: '卢森堡' },    // Quetschentaart，李子季水果挞
  { name: '马耳他蜂蜜圈', parentcategories: '马耳他' },    // Qagħaq tal-għasel，圣诞蜜糖馅圈
  { name: '布斯特伦戈蛋糕', parentcategories: '圣马力诺' }, // Bustrengo，苹果核桃玉米糕
  // ===== 拉鲁斯糕点正典批次 =====
  // 法国（拉鲁斯词条最密集的国家）
  { name: '朗姆巴巴', parentcategories: '法国' },          // Baba au rhum，洛林诞生的朗姆酒糖浆蛋糕
  { name: '萨瓦兰', parentcategories: '法国' },            // Savarin，巴黎 1845 年环形糖浆蛋糕
  { name: '夏洛特', parentcategories: '法国' },            // Charlotte，卡汉姆为沙皇亚历山大一世所创
  { name: '克拉芙缇', parentcategories: '法国' },          // Clafoutis，利穆赞樱桃蛋奶派
  { name: '诺曼底苹果挞', parentcategories: '法国' },      // Tarte normande，杏仁奶油苹果挞
  { name: '国王饼', parentcategories: '法国' },            // Galette des rois，主显节杏仁千层饼
  { name: '焦糖泡芙塔', parentcategories: '法国' },        // Croquembouche，焦糖脆皮泡芙塔
  { name: '修女泡芙', parentcategories: '法国' },          // Religieuse，叠层泡芙"修女"
  { name: '巴黎布雷斯特', parentcategories: '法国' },      // Paris-Brest，1910 环形车轮泡芙
  { name: '圣多诺黑', parentcategories: '法国' },          // Saint-Honoré，焦糖小泡芙奶油塔
  { name: '浮岛', parentcategories: '法国' },              // Île flottante，漂浮岛蛋白霜
  { name: '法式吐司', parentcategories: '法国' },          // Pain perdu，"失落的面包"
  { name: '香料面包', parentcategories: '法国' },          // Pain d'épices，第戎/兰斯蜂蜜香料糕
  { name: '热那亚蛋糕', parentcategories: '法国' },        // Génoise，法式海绵蛋糕基础
  { name: '舒芙蕾', parentcategories: '法国' },            // Soufflé
  { name: '糖渍栗子', parentcategories: '法国' },          // Marrons glacés，阿尔代什糖衣栗子
  { name: '普罗旺斯杂果糖', parentcategories: '法国' },    // Mendiants，四大修会坚果果干巧克力片
  { name: '蒙特利马牛轧糖', parentcategories: '法国' },    // Nougat de Montélimar
  { name: '可丽饼', parentcategories: '法国' },            // Crêpe，布列塔尼薄饼（含火焰橙香 Suzette 变体）
  { name: '布列塔尼焦糖酥', parentcategories: '法国' },    // Kouign-amann，"黄油糕"
  { name: '达克瓦兹', parentcategories: '法国' },          // Dacquoise，达克斯杏仁蛋白霜层糕
  { name: '费南雪', parentcategories: '法国' },            // Financier，金条形杏仁黄油小糕
  { name: '圣特罗佩奶油挞', parentcategories: '法国' },    // Tarte tropézienne，1955 年起名
  { name: '法式奶黄挞', parentcategories: '法国' },        // Flan pâtissier
  { name: '布里欧修', parentcategories: '法国' },          // Brioche，黄油蛋香面包
  { name: '可颂', parentcategories: '法国' },              // Croissant，源自奥地利 kipferl、定型于巴黎
  { name: '柠檬挞', parentcategories: '法国' },            // Tarte au citron
  // 意大利补充
  { name: '卡萨塔蛋糕', parentcategories: '意大利' },      // Cassata，西西里里科塔果干糖霜蛋糕
  { name: '潘多罗面包', parentcategories: '意大利' },      // Pandoro，维罗纳星形圣诞面包
  { name: '意式冰沙', parentcategories: '意大利' },        // Granita，西西里半冰沙
  { name: '那不勒斯蜂蜜炸球', parentcategories: '意大利' }, // Struffoli，圣诞蜂蜜彩糖珠
  // 伊比利亚补充
  { name: '圣地亚哥杏仁蛋糕', parentcategories: '西班牙' }, // Tarta de Santiago，朝圣之路杏仁蛋糕
  { name: '西班牙牛轧糖', parentcategories: '西班牙' },    // Turrón de Alicante
  { name: '葡式海绵蛋糕', parentcategories: '葡萄牙' },    // Pão de ló
  // 德国补充
  { name: '多瑙波纹蛋糕', parentcategories: '德国' },      // Donauwelle，樱桃巧克力波浪
  { name: '蜂蜇蛋糕', parentcategories: '德国' },          // Bienenstich，蜂蜜杏仁顶奶油蛋糕
  // 英国补充
  { name: '圣诞布丁', parentcategories: '英国' },          // Christmas pudding，果干蒸布丁
  { name: '苹果酥', parentcategories: '英国' },            // Apple crumble
  { name: '贝克韦尔布丁', parentcategories: '英国' },      // Bakewell pudding，德比郡果酱杏仁挞
  // 荷兰补充
  { name: '荷兰苹果派', parentcategories: '荷兰' },        // Appeltaart，肉桂 lattice 苹果派
];
