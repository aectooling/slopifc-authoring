import { useState } from "react";
import type { Product } from "./scene";

type Status = "added" | "changed" | "removed" | "unresolved";
type Row = {
  status: Status;
  guid: string | null;
  label: string;
  class: string;
  fields: { name: string; before: string | null; after: string | null }[];
};
export type Impact = {
  from: string;
  to: string;
  incomplete?: string;
  evidence: {
    unchanged: number | null;
    products: {
      status: Status;
      guid: string;
      name: string;
      class: string;
      reasons: string;
    }[];
    details: string;
  };
  totals: {
    label: string;
    unit: string;
    basis?: "measured" | "declared" | null;
    before: number | null;
    after: number | null;
    partial: boolean;
  }[];
  unavailable: [number, number];
  without_net_volume?: [number, number];
  schedule: Row[];
  orders: Row[];
  takeoff: Row[];
};

// Only the playground edits the parameters. The extension compares against
// a file chosen in the host and keeps the preview read-only.
export type Options = {
  names: string[];
  selected: number;
  select: (index: number) => void;
  save?: () => void;
  load: () => void;
  apply?: () => void;
  remove?: () => void;
  download?: () => void;
  close: () => void;
  notice?: string;
};

const fmt = new Intl.NumberFormat("en", { maximumSignificantDigits: 9 });
const display = (value: number | null) =>
  value === null ? "unknown" : fmt.format(value);
const units: Record<string, string> = { m2: "m²", m3: "m³" };
export const tint = {
  added: "#008964",
  changed: "#e28012",
  removed: "#ad3840",
  unresolved: "#9956c8",
};

export function ImpactPanel({
  impact,
  options,
  products,
  pick,
}: {
  impact?: Impact;
  options?: Options;
  products: Product[];
  pick: (p: Product) => void;
}) {
  const [expanded, expand] = useState(true);
  const [sections, setSections] = useState<Record<string, boolean>>({});
  const section = (key: string) => ({
    open: !!sections[key],
    onToggle: (e: React.SyntheticEvent<HTMLDetailsElement>) => {
      const open = e.currentTarget.open;
      setSections((s) => (s[key] === open ? s : { ...s, [key]: open }));
    },
  });
  const byId = new Map(products.map((p) => [p.guid, p]));
  function link(guid: string | null, name: string, status: Status) {
    const p = guid && byId.get(guid);
    return (
      <>
        <small className={status}>{status}</small>{" "}
        {p ? <button onClick={() => pick(p)}>{name}</button> : name}
      </>
    );
  }
  const changes = impact?.evidence.products;
  const withoutNetVolume = impact?.without_net_volume;
  return (
    <aside className="impact" aria-label="Design options and impact">
      <header>
        <button aria-expanded={expanded} onClick={() => expand(!expanded)}>
          {expanded ? "▾" : "▸"}{" "}
          {impact ? impact.from + " → " + impact.to : "Design options"}
        </button>
        {options && (
          <button onClick={options.close} aria-label="Close design options">
            ×
          </button>
        )}
      </header>
      {expanded && (
        <>
          {options && (
            <>
              <div className="compare">
                <select
                  aria-label="Compare current edits against"
                  value={options.selected}
                  onChange={(e) => options.select(Number(e.target.value))}
                >
                  {options.names.map((name, i) => (
                    <option key={i} value={i}>
                      {name}
                    </option>
                  ))}
                </select>
                <button
                  disabled={!options.apply}
                  onClick={options.apply}
                  title="Apply this option to the editable numbers and switches"
                >
                  Try option
                </button>
              </div>
              <nav>
                <button disabled={!options.save} onClick={options.save}>
                  Save current
                </button>
                <button onClick={options.load}>Import</button>
                <button disabled={!options.download} onClick={options.download}>
                  Download
                </button>
                {options.remove && (
                  <button onClick={options.remove}>Delete</button>
                )}
              </nav>
              {options.notice && <p role="status">{options.notice}</p>}
            </>
          )}
          {impact && changes && (
            <>
              {impact.incomplete && (
                <p>Partial IFC comparison · {impact.incomplete}</p>
              )}
              {!withoutNetVolume && (
                <p role="status">
                  Update the compiler to see net volumes and takeoff coverage.
                </p>
              )}
              <table>
                <thead>
                  <tr>
                    <th>Impact</th>
                    <th>Before</th>
                    <th>After</th>
                    <th>Change</th>
                  </tr>
                </thead>
                <tbody>
                  {impact.totals.map(
                    ({ label, unit, basis, before, after, partial }) => {
                      if (unit === "m3" && !withoutNetVolume) return null;
                      const delta =
                        partial || before === null || after === null
                          ? null
                          : after - before;
                      return (
                        <tr key={label + (basis ?? "")}>
                          <th>
                            {label}{" "}
                            <span>
                              {basis && basis + " · "}
                              {units[unit] ?? unit}
                              {partial && " · partial"}
                            </span>
                          </th>
                          <td>{display(before)}</td>
                          <td>{display(after)}</td>
                          <td>
                            {delta === null
                              ? "—"
                              : (delta > 0 ? "+" : "") + fmt.format(delta)}
                          </td>
                        </tr>
                      );
                    },
                  )}
                </tbody>
              </table>
              {withoutNetVolume && impact.totals.some((m) => m.partial) && (
                <p>
                  Partial volumes cover only products with a value on that basis.
                  Changes are hidden for these rows.
                </p>
              )}
              {withoutNetVolume?.some(Boolean) && (
                <p>
                  Scheduled products with material but no recognized net volume ·{" "}
                  {withoutNetVolume.join(" → ")}
                </p>
              )}
              {impact.unavailable.some(Boolean) && (
                <p>
                  Unavailable measurements · {impact.unavailable.join(" → ")}.
                  Check the takeoff notes.
                </p>
              )}
              <div className="key">
                {(["added", "changed", "removed", "unresolved"] as const).map(
                  (status) => {
                    const count = changes.filter(
                      (p) => p.status === status,
                    ).length;
                    return count ? (
                      <small className={status} key={status}>
                        {count} {status}
                      </small>
                    ) : null;
                  },
                )}
              </div>
              <details {...section("products")}>
                <summary>
                  IFC products · {changes.length} affected
                  {impact.evidence.unchanged != null &&
                    " · " + impact.evidence.unchanged + " unchanged"}
                </summary>
                {sections.products &&
                  changes.map((p, i) => (
                    <div className="item" key={i}>
                      {link(p.guid, p.name || p.guid, p.status)}
                      <span>
                        {p.class} · {p.reasons || p.status}
                      </span>
                    </div>
                  ))}
              </details>
              {(["schedule", "orders", "takeoff"] as const).map((report, i) => (
                <details key={report} {...section(report)}>
                  <summary>
                    {
                      [
                        "Product schedule",
                        "Door and window orders",
                        "Quantity takeoff",
                      ][i]
                    }{" "}
                    · {impact[report].length} affected
                  </summary>
                  {sections[report] &&
                    impact[report].map((row, j) => (
                      <div className="item" key={j}>
                        {link(row.guid, row.label, row.status)}
                        {row.fields.map((f) => (
                          <span key={f.name}>
                            {f.name} · {f.before || "—"} → {f.after || "—"}
                          </span>
                        ))}
                      </div>
                    ))}
                </details>
              ))}
              {impact.evidence.details && (
                <details>
                  <summary>IFC details</summary>
                  <pre>{impact.evidence.details}</pre>
                </details>
              )}
            </>
          )}
        </>
      )}
    </aside>
  );
}
