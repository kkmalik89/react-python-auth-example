
from azure.storage.blob import BlobServiceClient

def list_blob_page(
    client: BlobServiceClient,
    container_name: str,
    continuation_token: str | None = None,
) -> dict[str, object]:
    container = client.get_container_client(container_name)

    pages = container.list_blobs(
        results_per_page=1,
    ).by_page(continuation_token=continuation_token)

    try:
        page = next(pages)
    except StopIteration:
        return {"names": [], "next_token": None}

    names = [blob.name for blob in page]

    return {
        "names": names,
        "next_token": pages.continuation_token,
    }