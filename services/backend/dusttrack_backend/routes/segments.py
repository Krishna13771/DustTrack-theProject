from collections import defaultdict

import logging

from fastapi import APIRouter, Depends

from ..core.container import Container
from ..core.deps import get_container, require_any_user, require_role
from ..core.errors import AppError
from ..models.domain import Role, Segment, User
from ..schemas.api import ErrorResponse, SegmentCreateRequest, SegmentListResponse, SegmentOut
from ..services.presenters import segment_out

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/segments", tags=["segments"])


def _visible_inspections(container: Container, user: User, segment_id: str | None = None):
    inspector_id = user.id if user.role == Role.INSPECTOR else None
    return container.inspections.list(inspector_id=inspector_id, segment_id=segment_id)


@router.get("", response_model=SegmentListResponse, summary="List road segments with latest inspection summary")
def list_segments(user: User = Depends(require_any_user), container: Container = Depends(get_container)):
    by_segment = defaultdict(list)
    for inspection in _visible_inspections(container, user):
        by_segment[inspection.segment_id].append(inspection)
    items = [segment_out(s, by_segment.get(s.id, [])) for s in container.segments.list()]
    return SegmentListResponse(items=items, total=len(items))


@router.post("", response_model=SegmentOut, status_code=201,
             responses={403: {"model": ErrorResponse}, 409: {"model": ErrorResponse}},
             summary="Add a road segment for inspectors to inspect (supervisor only)")
def create_segment(body: SegmentCreateRequest, user: User = Depends(require_role(Role.SUPERVISOR)),
                   container: Container = Depends(get_container)):
    segment = Segment(
        id="",  # assigned by the repository
        name=body.name,
        ward=body.ward,
        road_category=body.road_category,
        length_km=round(body.length_km, 3),
        latitude=body.latitude,
        longitude=body.longitude,
        # A supervisor gives one location; stored as a single GeoJSON position [longitude, latitude].
        coordinates=[[body.longitude, body.latitude]],
        description=body.description,
    )
    created = container.segments.create_with_next_id(segment)
    if created is None:
        raise AppError(409, "SEGMENT_EXISTS", f"A road named '{body.name}' already exists in {body.ward}")
    logger.info("Segment %s added by %s", created.id, user.id)
    return segment_out(created, [])


@router.get("/{segment_id}", response_model=SegmentOut, responses={404: {"model": ErrorResponse}})
def get_segment(segment_id: str, user: User = Depends(require_any_user), container: Container = Depends(get_container)):
    segment = container.segments.get(segment_id)
    if not segment:
        raise AppError(404, "SEGMENT_NOT_FOUND", "Road segment not found")
    return segment_out(segment, _visible_inspections(container, user, segment_id))
