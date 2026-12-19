import { List, ActionPanel, Action, showToast, Toast, getPreferenceValues, LocalStorage } from "@raycast/api";
import { useState, useEffect } from "react";

export default function Command() {
  const [query, setQuery] = useState("");
  const [loading, setLoading] = useState(true);
  useEffect(() => { LocalStorage.setItem("last", "ok").then(() => setLoading(false)); }, []);
  const assets = ["Laptop LT-0042", "Monitor MO-0815", "Switch SW-0007"].filter((a) => a.toLowerCase().includes(query.toLowerCase()));
  return (
    <List isLoading={loading} searchBarPlaceholder="Assets suchen …" onSearchTextChange={setQuery} isShowingDetail>
      <List.Section title="Assets" subtitle={`${assets.length}`}>
        {assets.map((a) => (
          <List.Item key={a} title={a} subtitle="Jira Assets" accessories={[{ text: "aktiv" }]}
            detail={<List.Item.Detail markdown={`# ${a}\n\nStandort: Wien`} />}
            actions={<ActionPanel>
              <Action.CopyToClipboard title="Kopieren" content={a} />
              <Action title="Toast" onAction={() => showToast({ style: Toast.Style.Success, title: `Gewählt: ${a}` })} />
            </ActionPanel>} />
        ))}
      </List.Section>
    </List>
  );
}
