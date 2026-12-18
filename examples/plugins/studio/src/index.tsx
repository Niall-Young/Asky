import { h, Action, ActionPanel, Columns, Description, Detail, Divider, Field, Form, Grid, Group,
  Item, List, Navigation, Preview, Storage, showToast, useState, validationError,
  type Context, type Values } from "@asky/sdk";

const shoots = [
  ["岛屿来信", "外景拍摄", "06 月 12 日", "海边公路", "日出前在灯塔集合，沿海岸线拍摄晨雾和潮水"],
  ["山间小屋", "建筑摄影", "06 月 15 日", "松林民宿", "拍摄室内陈设和面向树林的露台，保留自然光"],
  ["夏日餐桌", "静物摄影", "06 月 18 日", "海盐一棚", "准备白色桌布和当季水果，补拍冰饮特写"],
  ["慢速列车", "人物专访", "06 月 22 日", "旧火车站", "先录环境音，再拍站台上的人物肖像"],
  ["雨后散步", "街头纪实", "06 月 25 日", "南岸老街", "记录雨后的巷口、招牌和行人倒影"],
  ["午间花房", "静物摄影", "06 月 28 日", "海盐二棚", "窗边布置鲜切花，拍摄明暗两套构图"]
];
const names = shoots.map(x => x[0]);
const draft = (key: string) => Storage.get<Values>(key, {});
const pack = (key: string) => (values: Values) => {
  const { password, ...record } = values;
  Storage.set(key, record);
  Navigation.pop();
  showToast("已保存");
};
const matches = (text: string, query: string) => text.toLowerCase().includes(query.trim().toLowerCase());

function brief(index: number) {
  const [title, style, date, place, notes] = shoots[index];
  return ({settings}: Context) => <Detail title={title}
    text={`**${title}**\n\n${notes}。\n\n**交付要求**\n精修照片 12 张，横版和竖版各 6 张。\n统一导出为 \`sRGB\`，保留高分辨率原片。`}
    metadata={[{ label: "项目类型", value: style }, { label: "拍摄日期", value: date },
      { label: "集合地点", value: place }, { label: "团队", value: String(settings.team || "海盐工作室") },
      { label: "编辑", value: "⌘ E", keycap: true }]}>
    <Action title="复制拍摄要求" type="copy" value={notes} />
    <Action title="编辑邀请函" shortcut="cmd+e" onAction={() => Navigation.push(invitation(title))} />
  </Detail>;
}

function projects({ query, settings }: Context) {
  const filtered = shoots.filter(item => matches(item.join(" "), query));
  if (settings.order === "项目名称") filtered.sort((a, b) => a[0].localeCompare(b[0]));
  return <List placeholder="搜索项目或地点" empty="没有匹配的项目">
    {filtered.map(item => {
      const [title, style, date, place, notes] = item;
      const starred = Storage.get(title, false);
      return <Item id={title} title={title} subtitle={style} detail={settings.notes === false ? title :
          [title, notes, settings.credit].filter(Boolean).join("\n\n")}
          metadata={[{ label: "日期", value: date }, { label: "地点", value: place }]}>
        <Action title="查看详情" onAction={() => Navigation.push(brief(shoots.indexOf(item)))} />
        <Action title="编辑邀请函" shortcut="cmd+e" onAction={() => Navigation.push(invitation(title))} />
        <ActionPanel title="复制">
          <Action title="复制项目名称" type="copy" value={title} shortcut="cmd+c" />
          <Action title="复制集合地点" type="copy" value={place} shortcut="cmd+shift+c" />
        </ActionPanel>
        <Action title={starred ? "取消收藏" : "收藏项目"} shortcut="cmd+d" onAction={() => {
          Storage.set(title, !starred);
          showToast(starred ? "已取消收藏" : "已收藏项目");
        }} />
        <Action title="重置邀请函" confirm={`清除「${title}」的邀请函草稿？`}
          onAction={() => { Storage.set("letter-" + title, {}); showToast("已重置邀请函"); }} />
      </Item>;
    })}
  </List>;
}

function board({query}: Context) {
  return <Grid title="拍摄看板" columns={3} placeholder="搜索拍摄项目" empty="没有匹配的项目">
    {shoots.filter(item => matches(item.join(" "), query)).map(item =>
      <Item id={item[0]} title={item[0]} subtitle={item[2]}>
        <Action title="查看详情" onAction={() => Navigation.push(brief(shoots.indexOf(item)))} />
      </Item>)}
  </Grid>;
}

function project() {
  const data = draft("project");
  return <Form title="新建项目">
    <Group id="info">
      <Field id="name" label="项目名称" type="text" initial={data.name ?? names[0]} autoFocus required />
      <Field id="count" label="交付张数" type="number" initial={data.count ?? "12"} required />
      <Field id="password" label="临时口令" type="password" prompt="输入口令" initial="salt-0624" />
    </Group>
    <Group id="plan">
      <Field id="type" label="拍摄类型" type="select" initial={data.type ?? "外景拍摄"}
        options={["外景拍摄", "建筑摄影", "静物摄影", "人物专访", "街头纪实"]} />
      <Field id="remind" label="提前一天提醒" type="toggle" initial={data.remind ?? "true"} />
      <Field id="share" label="共享给团队" type="toggle" initial={data.share ?? "false"} />
    </Group>
    <Action title="保存" onAction={values => {
      if (!Number.isInteger(Number(values.count)) || Number(values.count) < 1)
        return validationError("交付张数至少为 1 张", "count");
      pack("project")(values);
    }} />
  </Form>;
}

function invitation(title: string) {
  return ({settings}: Context) => {
    const key = "letter-" + title;
    const data = draft(key);
    const [body, setBody] = useState(data.content ?? "你好，{姓名}：\n\n邀请你参加「{项目}」的拍摄。\n我们在{地点}集合，期待见面！");
    const [name, setName] = useState(data.guest ?? "林晓");
    const [place, setPlace] = useState(data.location ?? shoots.find(s => s[0] === title)![3]);
    const [sign, setSign] = useState(data.sign ?? "true");
    const preview = body.replaceAll("{姓名}", () => name).replaceAll("{项目}", () => title).replaceAll("{地点}", () => place);
    return <Form title="编辑邀请函">
      <Columns id="columns">
        <Group id="main">
          <Field id="content" type="editor" label="邀请内容" value={body} onChange={setBody} tokens={["{姓名}", "{项目}", "{地点}"]} autoFocus />
          <Preview id="preview" label="展开预览" text={preview + (sign === "true" ? "\n\n" + (settings.team || "海盐工作室") : "")} />
        </Group>
        <Group id="attributes">
          <Field id="guest" type="text" label="姓名" value={name} onChange={setName} />
          <Field id="location" type="text" label="集合地点" value={place} onChange={setPlace} />
          <Field id="sign" type="toggle" label="附上团队署名" value={sign} onChange={setSign} />
        </Group>
      </Columns>
      <Action title="保存" onAction={pack(key)} />
    </Form>;
  };
}

function choices() {
  const data = draft("choices");
  return <Form title="交付偏好">
    <Field id="format" label="文件格式" type="choices" options={["JPEG", "PNG", "TIFF"]} initial={data.format ?? "JPEG"} />
    <Divider id="line" />
    <Field id="edits" label="后期处理" type="tags" options={["色彩校正", "人像精修", "画面裁切"]} initial={data.edits ?? "色彩校正\n画面裁切"} />
    <Action title="保存" onAction={pack("choices")} />
  </Form>;
}

function files() {
  const data = draft("files");
  return <Form title="交付文件">
    <Group id="assets" label="素材">
      <Field id="source" label="拍摄清单" type="file" initial={data.source ?? "岛屿来信 / 拍摄清单.pdf"} />
      <Field id="output" label="导出目录" type="folder" initial={data.output ?? "岛屿来信 / 精修照片"} />
    </Group>
    <Description id="requirements" text="精修照片 12 张，横版和竖版各 6 张" />
    <Field id="instructions" label="交付备注" type="editor" initial={data.instructions ?? "保留原始文件名，另附一份低分辨率预览。"} />
    <Action title="保存" onAction={pack("files")} />
  </Form>;
}

function schedule() {
  const data = draft("schedule");
  return <Form title="拍摄日程">
    <Field id="date" label="拍摄日期" type="date" initial={data.date ?? "2027-06-12"} />
    <Field id="time" label="集合时间" type="time" initial={data.time ?? "06:30"} />
    <Field id="when" label="开拍时间" type="datetime" initial={data.when ?? "2027-06-12 07:00"} />
    <Field id="length" label="单组时长" type="duration" initial={data.length ?? "25:00"} />
    <Action title="保存" onAction={pack("schedule")} />
  </Form>;
}

function ranges() {
  const data = draft("ranges");
  return <Form title="预订档期">
    <Field id="days" label="外景日期" type="date_range" initial={data.days ?? "2027-06-12 – 2027-06-16"} />
    <Field id="hours" label="每日开放时间" type="time_range" initial={data.hours ?? "09:00 – 17:30"} />
    <Field id="slot" label="影棚预订" type="datetime_range" initial={data.slot ?? "2027-06-15 13:30 – 16:30"} />
    <Action title="保存" onAction={pack("ranges")} />
  </Form>;
}

function precision() {
  const data = draft("precision");
  return <Form title="延时摄影">
    <Field id="start" label="开始时间" type="time" components={["hour","minute","second"]} initial={data.start ?? "06:15:30"} />
    <Field id="interval" label="快门间隔" type="duration" components={["second"]} initial={data.interval ?? "08"} />
    <Field id="total" label="拍摄总时长" type="duration" components={["hour","minute","second"]} initial={data.total ?? "01:20:00"} />
    <Action title="保存" onAction={pack("precision")} />
  </Form>;
}

const pages = [
  ["projects", "项目清单", "列表与预览", projects], ["board", "拍摄看板", "网格", board],
  ["brief", "拍摄要求", "详情与属性", brief(0)], ["project", "新建项目", "基础表单", project],
  ["letter", "编辑邀请函", "双栏编辑", invitation(names[0])], ["choices", "交付偏好", "单选与多选", choices],
  ["files", "交付文件", "文件与文件夹", files], ["schedule", "拍摄日程", "日期与时间", schedule],
  ["ranges", "预订档期", "起止范围", ranges], ["precision", "延时摄影", "精确计时", precision]
] as const;

export default function studio(context: Context) {
  const {command, query} = context;
  const direct = pages.find(([id]) => id === command);
  if (direct) return direct[3](context);
  return <List placeholder="搜索工作室功能" empty="没有匹配的功能">
    {pages.filter(([, title, hint]) => matches(title + hint, query)).map(([id, title, hint, open]) =>
      <Item id={id} title={hint} subtitle={title} section={["projects","board","brief"].includes(id) ? "项目" : "制作"}>
        <Action title="打开" onAction={() => Navigation.push(open)} />
      </Item>)}
  </List>;
}
