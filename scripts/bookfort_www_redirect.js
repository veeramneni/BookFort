// CloudFront Functions, viewer-request, cloudfront-js-2.0.
function handler(event) {
  var request = event.request;
  if (request.headers.host.value.toLowerCase() !== 'www.bookfort.app') {
    return request;
  }

  // CloudFront supplies URL-encoded keys and values. Keep repeated parameters.
  var params = [];
  var query = request.querystring;
  Object.keys(query).forEach(function (key) {
    var field = query[key];
    (field.multiValue || [field]).forEach(function (entry) {
      params.push(key + '=' + entry.value);
    });
  });
  var suffix = params.length ? '?' + params.join('&') : '';
  return {
    statusCode: 301,
    statusDescription: 'Moved Permanently',
    headers: { location: { value: 'https://bookfort.app' + request.uri + suffix } }
  };
}
