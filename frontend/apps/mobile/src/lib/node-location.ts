export function nodeLocation(spaceId: string, nodeId: string, nodeType: string, parentId = '0') {
  if (nodeType === 'FOLDER') {
    return `/files/${spaceId}/folders/${nodeId}`
  } else {
    const base = parentId && parentId !== '0' ? `/files/${spaceId}/folders/${parentId}` : `/files/${spaceId}`
    return { path: base, query: { preview: nodeId } }
  }
}
