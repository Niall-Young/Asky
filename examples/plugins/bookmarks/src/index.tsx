import { h, Action, Field, Form, Item, List, Navigation, Storage, showToast,
  validationError, type Context } from "@asky/sdk";

type Bookmark = { id: string; name: string; url: string; category: string };
const all = () => Storage.get<Bookmark[]>("items", []);
function edit(item?: Bookmark) {
  Navigation.push(() => <Form title={item ? "编辑收藏" : "新建收藏"}>
    <Field id="name" type="text" label="名称" initial={item?.name} required />
    <Field id="url" type="text" label="网址" initial={item?.url} required />
    <Field id="category" type="text" label="分类" initial={item?.category} />
    <Action title="保存" onAction={({ name, url, category }) => {
      url = url.trim();
      if (!/^https?:\/\/[a-z0-9.-]+(?::\d+)?(?:[/?#][^\s]*)?$/i.test(url))
        return validationError("请输入有效的 HTTP 或 HTTPS 网址");
      const next = { id: item?.id ?? String(Date.now()), name: name.trim(), url, category: category.trim() };
      Storage.set("items", [next, ...all().filter(x => x.id !== item?.id)]);
      Navigation.pop();
      showToast("已保存");
    }} />
  </Form>);
}

function categories() {
  return <List empty="暂无分类">
    {[...new Set(all().map(x => x.category).filter(Boolean))].map(name =>
      <Item id={name} title={name}>
        <Action title="查看" onAction={() => Navigation.push(ctx => bookmarks(ctx, name))} />
      </Item>)}
  </List>;
}

export default function bookmarks({ query, settings }: Context, category?: string) {
  const items = all().filter(item => (!category || category === item.category) &&
    [item.name, item.url, item.category].some(s => s.toLowerCase().includes(query.toLowerCase())));
  if (settings.order === "名称") items.sort((a,b) => a.name.localeCompare(b.name));
  return <List placeholder="搜索收藏" empty="暂无匹配的收藏">
    {items.map(item => <Item id={item.id} title={item.name} subtitle={settings.show_url ? item.url : item.category}
        detail={item.name + "\n\n" + item.url + "\n\n" + item.category}>
      <Action type="open" value={item.url} title="打开" />
      <Action type="copy" value={item.url} title="复制网址" />
      <Action title="编辑" shortcut="cmd+e" onAction={() => edit(item)} />
      <Action title="删除" confirm={"删除「" + item.name + "」？"}
        onAction={() => Storage.set("items", all().filter(x => x.id !== item.id))} />
    </Item>)}
    <Action title="新建收藏" shortcut="cmd+n" onAction={() => edit()} />
    {!category && <Action title="分类" onAction={() => Navigation.push(categories)} />}
  </List>;
}
