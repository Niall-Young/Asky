import { h, Grid, Item, Action, Storage, showToast, type Context } from "@asky/sdk";

export default function counter({ command }: Context) {
  let count = Storage.get<number>("count", 0);
  const save = (value: number) => {
    Storage.set("count", value);
    showToast(String(value));
  };
  if (command === "increment") save(++count);
  return <Grid title={String(count)} columns={2}>
    <Item id="plus" title={String(count)} subtitle="+1">
      <Action title="加一" onAction={() => save(count + 1)} />
    </Item>
    <Item id="reset" title="归零">
      <Action title="归零" confirm="将计数归零？" onAction={() => save(0)} />
    </Item>
  </Grid>;
}
