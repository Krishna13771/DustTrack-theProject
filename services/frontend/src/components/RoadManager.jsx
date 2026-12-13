import { useCallback, useEffect, useState } from "react";
import { api } from "../api";
import { titleCase } from "../lib/format";
import { ErrorBanner, Modal, SeverityBadge } from "./ui";

const CATEGORIES = ["ARTERIAL", "COLLECTOR", "LOCAL"];
const EMPTY = { name: "", ward: "", road_category: "COLLECTOR", length_km: "", latitude: "", longitude: "", description: "" };

function AddRoadForm({ onCreated, onCancel }) {
  const [form, setForm] = useState(EMPTY);
  const [busy, setBusy] = useState(false);
  const [locating, setLocating] = useState(false);
  const [error, setError] = useState("");
  const set = (key) => (e) => setForm((f) => ({ ...f, [key]: e.target.value }));

  function locateMe() {
    if (!navigator.geolocation) return setError("This browser cannot share its location.");
    setLocating(true);
    navigator.geolocation.getCurrentPosition(
      (pos) => {
        setForm((f) => ({ ...f, latitude: pos.coords.latitude.toFixed(5), longitude: pos.coords.longitude.toFixed(5) }));
        setLocating(false);
      },
      () => {
        setError("Location not available. Enter latitude and longitude by hand.");
        setLocating(false);
      },
      { enableHighAccuracy: true, timeout: 10000 }
    );
  }

  async function submit(e) {
    e.preventDefault();
    setBusy(true);
    setError("");
    try {
      const road = await api.createSegment({
        ...form,
        length_km: Number(form.length_km),
        latitude: Number(form.latitude),
        longitude: Number(form.longitude)
      });
      onCreated(road);
    } catch (err) {
      setError(err.message);
      setBusy(false);
    }
  }

  return (
    <form className="form" onSubmit={submit}>
      <p className="muted small">
        The road appears in every inspector's list straight away. The ID (SEG-…) is assigned automatically.
      </p>
      <label>
        Road name
        <input value={form.name} onChange={set("name")} required minLength={3} maxLength={120} autoFocus
          placeholder="e.g. Sector 24 Link Road" />
      </label>
      <div className="form-row">
        <label>
          Ward
          <input value={form.ward} onChange={set("ward")} required maxLength={40} placeholder="e.g. WARD-08" />
        </label>
        <label>
          Road category
          <select value={form.road_category} onChange={set("road_category")}>
            {CATEGORIES.map((c) => (
              <option key={c} value={c}>
                {titleCase(c)}
              </option>
            ))}
          </select>
        </label>
      </div>
      <div className="form-row">
        <label>
          Length (km)
          <input type="number" value={form.length_km} onChange={set("length_km")} required min="0.01" max="100" step="0.01" />
        </label>
        <label>
          Location
          <button type="button" className="btn btn-secondary" onClick={locateMe} disabled={locating}>
            {locating ? "Locating…" : "Use my location"}
          </button>
        </label>
      </div>
      <div className="form-row">
        <label>
          Latitude
          <input type="number" value={form.latitude} onChange={set("latitude")} required min="-90" max="90" step="any"
            placeholder="28.7402" />
        </label>
        <label>
          Longitude
          <input type="number" value={form.longitude} onChange={set("longitude")} required min="-180" max="180" step="any"
            placeholder="77.1001" />
        </label>
      </div>
      <label>
        Notes for inspectors <span className="muted">(optional)</span>
        <textarea value={form.description} onChange={set("description")} rows={2} maxLength={500}
          placeholder="e.g. residents report construction dust near the school gate" />
      </label>
      <ErrorBanner error={error} onDismiss={() => setError("")} />
      <div className="form-actions">
        <button className="btn btn-primary" disabled={busy}>
          {busy ? "Adding…" : "Add road"}
        </button>
        <button type="button" className="btn btn-ghost" onClick={onCancel} disabled={busy}>
          Cancel
        </button>
      </div>
    </form>
  );
}

export default function RoadManager({ onChanged }) {
  const [roads, setRoads] = useState([]);
  const [error, setError] = useState("");
  const [adding, setAdding] = useState(false);
  const [added, setAdded] = useState(null);

  const load = useCallback(async () => {
    try {
      setRoads((await api.segments()).items);
    } catch (err) {
      setError(err.message);
    }
  }, []);

  useEffect(() => {
    load();
  }, [load]);

  const toInspect = roads.filter((r) => r.inspection_count === 0).length;

  return (
    <section className="card">
      <div className="card-head">
        <h2>Roads</h2>
        <div className="form-actions">
          <span className="muted small">
            {roads.length} roads · {toInspect} not inspected yet
          </span>
          <button className="btn btn-primary" onClick={() => setAdding(true)}>
            + Add road
          </button>
        </div>
      </div>
      <ErrorBanner error={error} onDismiss={() => setError("")} />
      {added && (
        <p className="notice" role="status">
          Added <strong>{added.name}</strong> ({added.id}). Inspectors can now inspect it.
        </p>
      )}
      <div className="table-wrap">
        <table className="table table-static">
          <thead>
            <tr>
              <th>ID</th>
              <th>Road</th>
              <th>Ward</th>
              <th>Category</th>
              <th>Length</th>
              <th>Inspections</th>
              <th>Latest severity</th>
            </tr>
          </thead>
          <tbody>
            {roads.map((r) => (
              <tr key={r.id} className={added?.id === r.id ? "row-new" : ""}>
                <td className="mono small">{r.id}</td>
                <td>
                  {r.name}
                  {r.description && <div className="muted small">{r.description}</div>}
                </td>
                <td>{r.ward}</td>
                <td>{titleCase(r.road_category)}</td>
                <td>{r.length_km} km</td>
                <td>{r.inspection_count === 0 ? <span className="tag tag-warn">To inspect</span> : r.inspection_count}</td>
                <td>
                  <SeverityBadge severity={r.latest_inspection?.severity} />
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {adding && (
        <Modal title="Add a road to inspect" onClose={() => setAdding(false)}>
          <AddRoadForm
            onCancel={() => setAdding(false)}
            onCreated={(road) => {
              setAdding(false);
              setAdded(road);
              load();
              onChanged?.();
            }}
          />
        </Modal>
      )}
    </section>
  );
}
