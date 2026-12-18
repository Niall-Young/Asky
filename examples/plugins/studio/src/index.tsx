import { h, Action, ActionPanel, Columns, Description, Detail, Divider, Field, Form, Grid, Group,
  Item, List, Navigation, Preview, Storage, showToast, useState, validationError,
  type Context, type Values } from "@asky/sdk";

type Shoot = {
  id: string; title: string; subtitle: string; style: string; date?: string;
  details: boolean; notes?: string; legacy?: string; count?: string;
};
const shoots = () => Storage.get<Shoot[]>("projects", []);
const firstShoot = (): Shoot => shoots()[0] ?? {
  id: "sample", title: "岛屿来信", subtitle: "海边公路", style: "外景拍摄", details: true, notes: "日出前在灯塔集合"
};
const projectKey = (item: Shoot) => item.legacy ?? item.id;
const searchProjects = (query: string) => shoots().filter(item =>
  matches([item.title, item.subtitle, item.style, item.date, item.details && item.notes].filter(Boolean).join(" "), query));
const draft = (key: string) => Storage.get<Values>(key, {});
const pack = (key: string) => (values: Values) => {
  const { password, ...record } = values;
  Storage.set(key, record);
  Navigation.pop();
  showToast("已保存");
};
const matches = (text: string, query: string) => text.toLowerCase().includes(query.trim().toLowerCase());

function brief(item: Shoot) {
  const {title, style, date = "待定", subtitle: place} = item;
  const notes = item.details ? item.notes : undefined;
  const delivery = item.count ? `精修照片 ${item.count} 张` : "精修照片 12 张，横版和竖版各 6 张";
  return ({settings}: Context) => <Detail title={title}
    text={`**${title}**\n\n${notes ? notes + "\n\n" : ""}**交付要求**\n${delivery}。\n统一导出为 \`sRGB\`，保留高分辨率原片。`}
    metadata={[{ label: "项目类型", value: style }, { label: "拍摄日期", value: date },
      { label: "集合地点", value: place }, { label: "团队", value: String(settings.team || "海盐工作室") },
      { label: "编辑", value: "⌘ E", keycap: true }]}>
    <Action title="复制拍摄要求" type="copy" value={notes || delivery} />
    <Action title="编辑邀请函" shortcut="cmd+e" onAction={() => Navigation.push(invitation(item))} />
  </Detail>;
}

function projects(context: Context) {
  const { query, settings, recordID } = context;
  const selected = recordID && shoots().find(item => item.id === recordID);
  if (selected) return brief(selected)(context);
  const filtered = searchProjects(query);
  if (settings.order === "项目名称") filtered.sort((a, b) => a.title.localeCompare(b.title));
  return <List placeholder="搜索项目或地点" empty="没有匹配的项目">
    {filtered.map(item => {
      const {title, style, date = "待定", subtitle: place, notes} = item;
      const starred = Storage.get(projectKey(item), false);
      return <Item id={item.id} title={title} subtitle={style} detail={settings.notes === false || !item.details ? title :
          [title, notes, settings.credit].filter(Boolean).join("\n\n")}
          metadata={[{ label: "日期", value: date }, { label: "地点", value: place }]}>
        <Action title="查看详情" onAction={() => Navigation.push(brief(item))} />
        <Action title="编辑邀请函" shortcut="cmd+e" onAction={() => Navigation.push(invitation(item))} />
        <ActionPanel title="复制">
          <Action title="复制项目名称" type="copy" value={title} shortcut="cmd+c" />
          <Action title="复制集合地点" type="copy" value={place} shortcut="cmd+shift+c" />
        </ActionPanel>
        <Action title={starred ? "取消收藏" : "收藏项目"} shortcut="cmd+d" onAction={() => {
          Storage.set(projectKey(item), !starred);
          showToast(starred ? "已取消收藏" : "已收藏项目");
        }} />
        <Action title="重置邀请函" confirm={`清除「${title}」的邀请函草稿？`}
          onAction={() => { Storage.set("letter-" + projectKey(item), {}); showToast("已重置邀请函"); }} />
      </Item>;
    })}
  </List>;
}

function board({query}: Context) {
  return <Grid title="拍摄看板" columns={3} placeholder="搜索拍摄项目" empty="没有匹配的项目">
    {searchProjects(query).map(item =>
      <Item id={item.id} title={item.title} subtitle={item.date ?? "待定"}>
        <Action title="查看详情" onAction={() => Navigation.push(brief(item))} />
      </Item>)}
  </Grid>;
}

function project() {
  const data = draft("project");
  return <Form title="新建项目">
    <Group id="info">
      <Field id="name" label="项目名称" type="text" initial={data.name ?? firstShoot().title} autoFocus required />
      <Field id="place" label="集合地点" type="text" initial={data.place ?? firstShoot().subtitle} required />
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
      const title = values.name?.trim(), subtitle = values.place?.trim();
      if (!title || [...title].length > 200) return validationError("项目名称需为 1 到 200 个字符", "name");
      if (!subtitle) return validationError("请填写集合地点", "place");
      if (shoots().length >= 500) return validationError("拍摄项目已达 500 个");
      const id = "shoot-" + Date.now() + "-" + Math.random().toString(36).slice(2, 10);
      Storage.set("projects", [...shoots(), { id, title, subtitle, style: values.type ?? "外景拍摄",
        count: values.count, details: false }]);
      pack("project")(values);
    }} />
  </Form>;
}

function invitation(item: Shoot) {
  const title = item.title;
  return ({settings}: Context) => {
    const key = "letter-" + projectKey(item);
    const data = draft(key);
    const [body, setBody] = useState(data.content ?? "你好，{姓名}：\n\n邀请你参加「{项目}」的拍摄。\n我们在{地点}集合，期待见面！");
    const [name, setName] = useState(data.guest ?? "林晓");
    const [place, setPlace] = useState(data.location ?? item.subtitle);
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
  ["brief", "拍摄要求", "详情与属性", (ctx: Context) => brief(firstShoot())(ctx)], ["project", "新建项目", "基础表单", project],
  ["letter", "编辑邀请函", "双栏编辑", (ctx: Context) => invitation(firstShoot())(ctx)], ["choices", "交付偏好", "单选与多选", choices],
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
