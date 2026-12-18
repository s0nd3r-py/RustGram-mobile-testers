"""Validate the configured OpenAI vision/tool endpoint without logging secrets."""
import base64
import json
import os
import struct
import urllib.error
import urllib.request
import zlib


def main():
    def chunk(tag, data):
        return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', zlib.crc32(tag + data) & 0xffffffff)

    # Uniform red screenshot, no app data. The model must actually read it.
    png = (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 32, 32, 8, 2, 0, 0, 0))
           + chunk(b'IDAT', zlib.compress((b'\0' + b'\xff\0\0' * 32) * 32)) + chunk(b'IEND', b''))
    payload = {
        'model': os.environ.get('MODEL', 'gpt-6.1-sol'), 'store': False,
        'messages': [{'role': 'user', 'content': [
            {'type': 'text', 'text': 'Read this image and call record_color with its dominant color in lowercase English.'},
            {'type': 'image_url', 'image_url': {'url': 'data:image/png;base64,' + base64.b64encode(png).decode()}}
        ]}],
        'tools': [{'type': 'function', 'function': {'name': 'record_color', 'description': 'Record the observed color',
            'parameters': {'type': 'object', 'properties': {'color': {'type': 'string'}}, 'required': ['color'], 'additionalProperties': False}}}],
        'tool_choice': {'type': 'function', 'function': {'name': 'record_color'}},
        'max_completion_tokens': 1024,
    }
    request = urllib.request.Request(os.environ.get('LLM_BASE_URL', 'https://sub.omniai.cc/v1').rstrip('/') + '/chat/completions',
        data=json.dumps(payload).encode(), headers={'Content-Type': 'application/json', 'User-Agent': 'OpenAI/Python', 'Authorization': 'Bearer ' + os.environ['LLM_API_KEY']})
    try:
        with urllib.request.urlopen(request, timeout=120) as response:
            data = json.load(response)
        call = data['choices'][0]['message']['tool_calls'][0]['function']
        assert call['name'] == 'record_color' and json.loads(call['arguments'])['color'].lower() == 'red'
        print('PASS: gpt-6.1-sol image input and structured tool output')
    except urllib.error.HTTPError as exc:
        print('FAIL: provider HTTP status', exc.code)
        print('Response format:', 'json' if 'json' in exc.headers.get('Content-Type', '') else 'non-json')
        try:
            error = json.loads(exc.read(16384)).get('error', {})
            # Log only protocol error categories, never arbitrary response messages.
            import re
            for field in ('type', 'code'):
                value = error.get(field)
                if isinstance(value, str) and re.fullmatch(r'[a-zA-Z_0-9.-]{1,80}', value):
                    print('Provider error ' + field + ':', value)
        except Exception:
            pass
        raise SystemExit(1) from None
    except Exception as exc:
        print('FAIL: provider protocol/vision/tool check', type(exc).__name__)
        raise SystemExit(1) from None


if __name__ == '__main__':
    main()
