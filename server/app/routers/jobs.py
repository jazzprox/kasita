from fastapi import APIRouter, Depends

from ..deps import HouseholdAccess, household_access
from ..services import jobs

router = APIRouter(prefix="/api/households/{household_id}/jobs", tags=["jobs"])


@router.get("/{job_id}")
def job_status(job_id: str, a: HouseholdAccess = Depends(household_access)):
    """Poll a background AI job: status running | done | failed, with `result` or `error` (+ `code`)."""
    return jobs.get(a.household.id, job_id)
