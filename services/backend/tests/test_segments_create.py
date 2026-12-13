"""Supervisors add road segments; inspectors then see and inspect them."""

from conftest import submit_inspection

NEW_ROAD = {
    "name": "  Sector 24   Link Road ",
    "ward": "WARD-08",
    "road_category": "COLLECTOR",
    "length_km": 0.65,
    "latitude": 28.7402,
    "longitude": 77.1001,
    "description": "Reported by residents: construction dust near the school gate.",
}


def test_supervisor_adds_road_and_inspector_sees_it(client, inspector, supervisor):
    response = client.post("/api/segments", json=NEW_ROAD, headers=supervisor)
    assert response.status_code == 201
    road = response.json()
    assert road["id"] == "SEG-009"  # the seed has SEG-001..SEG-008
    assert road["name"] == "Sector 24 Link Road"  # whitespace normalised
    assert road["coordinates"] == [[77.1001, 28.7402]]
    assert road["inspection_count"] == 0 and road["latest_inspection"] is None

    listed = client.get("/api/segments", headers=inspector).json()
    assert listed["total"] == 9
    assert "SEG-009" in [s["id"] for s in listed["items"]]
    assert client.get("/api/segments/SEG-009", headers=inspector).json()["ward"] == "WARD-08"
    assert client.get("/api/dashboard/stats", headers=supervisor).json()["segments_total"] == 9


def test_ids_keep_counting_up(client, supervisor):
    first = client.post("/api/segments", json=NEW_ROAD, headers=supervisor).json()
    second = client.post("/api/segments", json={**NEW_ROAD, "name": "Another Road"}, headers=supervisor).json()
    assert (first["id"], second["id"]) == ("SEG-009", "SEG-010")


def test_inspector_can_inspect_a_new_road(client, inspector, supervisor):
    road_id = client.post("/api/segments", json=NEW_ROAD, headers=supervisor).json()["id"]
    response = submit_inspection(client, inspector, segment_id=road_id)
    assert response.status_code == 202, response.text
    detail = client.get(f"/api/segments/{road_id}", headers=inspector).json()
    assert detail["inspection_count"] == 1


def test_only_supervisors_can_add_roads(client, inspector):
    assert client.post("/api/segments", json=NEW_ROAD, headers=inspector).status_code == 403
    assert client.post("/api/segments", json=NEW_ROAD).status_code == 401


def test_duplicate_name_in_same_ward_is_rejected(client, supervisor):
    assert client.post("/api/segments", json=NEW_ROAD, headers=supervisor).status_code == 201
    duplicate = client.post("/api/segments", json={**NEW_ROAD, "name": "sector 24 link road"}, headers=supervisor)
    assert duplicate.status_code == 409 and duplicate.json()["error"]["code"] == "SEGMENT_EXISTS"
    other_ward = client.post("/api/segments", json={**NEW_ROAD, "ward": "WARD-09"}, headers=supervisor)
    assert other_ward.status_code == 201


def test_invalid_road_is_rejected(client, supervisor):
    for bad in (
        {**NEW_ROAD, "name": "   "},
        {**NEW_ROAD, "length_km": 0},
        {**NEW_ROAD, "latitude": 91},
        {**NEW_ROAD, "road_category": "HIGHWAY"},
        {k: v for k, v in NEW_ROAD.items() if k != "ward"},
    ):
        response = client.post("/api/segments", json=bad, headers=supervisor)
        assert response.status_code == 422, bad
        assert response.json()["error"]["code"] == "VALIDATION_ERROR"


def test_added_road_survives_restart_and_reseed(settings, fake_ai):
    from fastapi.testclient import TestClient

    from conftest import SUPERVISOR_PW, login
    from dusttrack_backend.main import create_app

    with TestClient(create_app(settings, ai_client=fake_ai)) as client:
        headers = login(client, "supervisor1", SUPERVISOR_PW)
        assert client.post("/api/segments", json=NEW_ROAD, headers=headers).status_code == 201
    with TestClient(create_app(settings, ai_client=fake_ai)) as client:
        headers = login(client, "supervisor1", SUPERVISOR_PW)
        assert client.get("/api/segments", headers=headers).json()["total"] == 9
